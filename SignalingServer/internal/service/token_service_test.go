package service

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/alicebob/miniredis/v2"
	"github.com/redis/go-redis/v9"
)

func TestSessionRevocationCoversAccessRefreshAndLegacy(t *testing.T) {
	for _, scope := range []TokenScope{ScopeUser, ScopeAdmin} {
		t.Run(string(scope), func(t *testing.T) {
			cache := miniredis.RunT(t)
			rdb := redis.NewClient(&redis.Options{Addr: cache.Addr()})
			defer rdb.Close()
			tokens := NewTokenService(rdb)
			ctx := context.Background()
			issue := func(id uint) SessionTokens {
				s, err := tokens.IssueSession(ctx, scope, id, SessionMetadata{})
				if err != nil {
					t.Fatal(err)
				}
				return s
			}
			first, second, other := issue(7), issue(7), issue(8)
			for key, raw := range map[string]string{"old": "7", "json": `{"subject_id":7}`} {
				if err := rdb.Set(ctx, tokens.accessKey(scope, key), raw, time.Hour).Err(); err != nil {
					t.Fatal(err)
				}
				if id, err := tokens.VerifyAccessToken(ctx, scope, key); id != 7 || err != nil {
					t.Fatal("legacy fixture not accepted")
				}
			}
			rotated, err := tokens.RotateRefreshToken(ctx, scope, first.RefreshToken)
			if err != nil {
				t.Fatal(err)
			}
			if _, err = tokens.VerifyAccessToken(ctx, scope, first.AccessToken); err != nil {
				t.Fatal("rotation invalidated active family")
			}
			cancelled, cancel := context.WithCancel(ctx)
			cancel()
			tokens.RevokeAllForSubject(cancelled, scope, 7)
			for _, key := range []string{"old", "json", first.AccessToken, second.AccessToken, rotated.AccessToken} {
				if _, err = tokens.VerifyAccessToken(ctx, scope, key); !errors.Is(err, ErrTokenNotFound) {
					t.Fatal("access survived revocation")
				}
			}
			if _, err = tokens.RotateRefreshToken(ctx, scope, rotated.RefreshToken); err == nil {
				t.Fatal("refresh survived revocation")
			}
			for _, live := range []SessionTokens{issue(7), other} {
				if _, err = tokens.VerifyAccessToken(ctx, scope, live.AccessToken); err != nil {
					t.Fatal("new or unrelated session revoked")
				}
			}
		})
	}
}

func TestRefreshRotationCannotReviveRemovedFamily(t *testing.T) {
	cache := miniredis.RunT(t)
	rdb := redis.NewClient(&redis.Options{Addr: cache.Addr()})
	defer rdb.Close()
	tokens := NewTokenService(rdb)
	ctx := context.Background()
	s, err := tokens.IssueSession(ctx, ScopeAdmin, 9, SessionMetadata{})
	if err != nil {
		t.Fatal(err)
	}
	cache.FastForward(AdminRefreshTokenTTL - time.Minute)
	fresh, err := tokens.RotateRefreshToken(ctx, ScopeAdmin, s.RefreshToken)
	if err != nil {
		t.Fatal(err)
	}
	cache.FastForward(2 * time.Minute)
	if _, err = tokens.VerifyAccessToken(ctx, ScopeAdmin, fresh.AccessToken); err != nil {
		t.Fatal("active family index expired", err)
	}
	if err = rdb.Del(ctx, tokens.userFamiliesKey(ScopeAdmin, 9)).Err(); err != nil {
		t.Fatal(err)
	}
	if _, err = tokens.RotateRefreshToken(ctx, ScopeAdmin, fresh.RefreshToken); !errors.Is(err, ErrRefreshInvalid) {
		t.Fatal("revived removed family")
	}
}

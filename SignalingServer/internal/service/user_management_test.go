package service

import (
	"database/sql"
	"errors"
	"strings"
	"testing"
	"time"

	"gorm.io/driver/postgres"
	"gorm.io/gorm"
	"quickdesk/signaling/internal/models"
)

func managementDryDB(t *testing.T) *gorm.DB {
	t.Helper()
	db, err := gorm.Open(postgres.New(postgres.Config{Conn: &sql.DB{}}), &gorm.Config{DisableAutomaticPing: true, DryRun: true, SkipDefaultTransaction: true})
	if err != nil {
		t.Fatal(err)
	}
	return db
}

func TestUserPaginationMatchesSortAndTieBreaker(t *testing.T) {
	db := managementDryDB(t)
	anchor := models.User{ID: 32, Username: "sample", Level: "V1", DeviceCount: 3,
		CreatedAt: time.Unix(1700000000, 123456000), UpdatedAt: time.Unix(1700000400, 123456000)}
	for _, field := range []string{"id", "username", "level", "created_at", "updated_at", "device_count"} {
		for _, order := range []string{"asc", "desc"} {
			key := UserSortKey(anchor, field)
			p := UserAdminListParams{Sort: field, Order: order, AfterID: anchor.ID, AfterKey: &key}
			q, err := userPage(db.Model(&models.User{}), p)
			if err != nil {
				t.Fatal(err)
			}
			stmt := q.Find(&[]models.User{}).Statement
			query := stmt.SQL.String()
			op := ">"
			if order == "desc" {
				op = "<"
			}
			expected := "id " + op + " $1"
			direction := strings.ToUpper(order)
			ordering := "ORDER BY id " + direction
			if field != "id" {
				expected = "(" + field + ", id) " + op + " ($1, $2)"
				ordering = "ORDER BY " + field + " " + direction + ",id " + direction
			}
			if !strings.Contains(query, expected) || !strings.Contains(query, ordering) {
				t.Fatalf("field=%s order=%s expected %s and %s, got %s", field, order, expected, ordering, query)
			}
			if stmt.Vars[len(stmt.Vars)-1] != anchor.ID {
				t.Fatalf("missing tie breaker %v", stmt.Vars)
			}
		}
	}
	invalid := "not-a-timestamp"
	if _, err := userPage(db, UserAdminListParams{Sort: "created_at", AfterID: 1, AfterKey: &invalid}); !errors.Is(err, ErrUserCursor) {
		t.Fatalf("bad cursor error %v", err)
	}
}

func TestManagedPatchPreservesExplicitZeroAndRejectsInvalidEdits(t *testing.T) {
	zero, negative, off, empty := 0, -1, false, ""
	long := strings.Repeat("9a", 37)
	invalidLevel := "V9"
	fields, err := (ManagedPatch{Phone: &empty, Email: &empty, DeviceCount: &zero, Status: &off, Password: &empty}).updates()
	if err != nil || len(fields) != 4 || fields["status"] != false || fields["device_count"] != 0 || fields["phone"] != "" || fields["email"] != "" {
		t.Fatalf("incorrect update %v: %v", fields, err)
	}
	for _, patch := range []ManagedPatch{{Username: &empty}, {DeviceCount: &negative}, {Level: &invalidLevel}, {Password: &long, Status: &off}} {
		if fields, err := patch.updates(); err == nil || fields != nil {
			t.Fatal("must reject invalid edits before any write")
		}
	}
}

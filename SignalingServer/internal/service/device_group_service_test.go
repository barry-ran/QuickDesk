package service

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"

	"gorm.io/gorm"

	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/repository"
)

func TestGroupPatchFieldsSeparateClearFromOmission(t *testing.T) {
	var patch GroupChanges
	if err := json.Unmarshal([]byte(`{"description":"", "color":""}`), &patch); err != nil {
		t.Fatal(err)
	}
	fields, err := patch.fields()
	if err != nil || len(fields) != 2 || fields["description"] != "" || fields["color"] != "" {
		t.Fatalf("clear not applied: %v %v", fields, err)
	}
	name := "  分店  "
	fields, err = (GroupChanges{Name: &name}).fields()
	if err != nil || len(fields) != 1 || fields["name"] != "分店" {
		t.Fatalf("partial change %v %v", fields, err)
	}
	blank := " \n "
	long := strings.Repeat("户", 101)
	for _, input := range []GroupChanges{{Name: &blank}, {Name: &long}} {
		if _, err := input.fields(); err == nil {
			t.Fatal("invalid name accepted")
		}
	}
}

func TestGroupListCountsVisibleMembersInOneQuery(t *testing.T) {
	db := managementDryDB(t)
	calls := 0
	failure := errors.New("count unavailable")
	if err := db.Callback().Query().After("gorm:query").Register("test:group_query", func(tx *gorm.DB) {
		calls++
		sql := tx.Statement.SQL.String()
		for _, fragment := range []string{"COUNT(devices.id) AS device_count", "LEFT JOIN device_group_members", "LEFT JOIN devices ON", "GROUP BY"} {
			if !strings.Contains(sql, fragment) {
				t.Fatalf("missing %s in %s", fragment, sql)
			}
		}
		tx.AddError(failure)
	}); err != nil {
		t.Fatal(err)
	}
	groups := NewDeviceGroupService(repository.NewDeviceGroupRepository(db))
	if _, err := groups.ListWithCounts(context.Background()); !errors.Is(err, failure) || calls != 1 {
		t.Fatalf("count failure suppressed or extra queries: calls=%d err=%v", calls, err)
	}
}

func TestGroupPatchCannotRecreateDeletedGroups(t *testing.T) {
	db := managementDryDB(t)
	calls := 0
	if err := db.Callback().Update().After("gorm:update").Register("test:group_update", func(q *gorm.DB) {
		calls++
		sql := q.Statement.SQL.String()
		if !strings.Contains(sql, "UPDATE") || !strings.Contains(sql, "description") || strings.Contains(sql, "name") || !strings.Contains(sql, "RETURNING") {
			t.Fatalf("unexpected patch %s", sql)
		}
		q.RowsAffected = 0
	}); err != nil {
		t.Fatal(err)
	}
	groups := NewDeviceGroupService(repository.NewDeviceGroupRepository(db))
	blank := ""
	if _, err := groups.Patch(context.Background(), 1, GroupChanges{Description: &blank}); !errors.Is(err, gorm.ErrRecordNotFound) || calls != 1 {
		t.Fatalf("stale target ignored: calls=%d err=%v", calls, err)
	}
	if err := groups.Create(context.Background(), &models.DeviceGroup{Name: "  "}); !errors.Is(err, ErrGroupName) {
		t.Fatalf("empty creation: %v", err)
	}
}

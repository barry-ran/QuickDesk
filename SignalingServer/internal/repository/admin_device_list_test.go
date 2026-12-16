package repository

import (
	"context"
	"slices"
	"strings"
	"testing"

	"quickdesk/signaling/internal/models"

	"gorm.io/driver/postgres"
	"gorm.io/gorm"
)

func TestAdminDeviceOrderUsesCompositeCursorAndBoundFilters(t *testing.T) {
	db, err := gorm.Open(postgres.New(postgres.Config{}), &gorm.Config{DryRun: true, DisableAutomaticPing: true})
	if err != nil {
		t.Fatal(err)
	}
	sqlDB, err := db.DB()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = sqlDB.Close() })
	repo := NewDeviceRepository(db)
	for _, tc := range []struct {
		sort, order, field, direction, comparison string
	}{
		{"id", "asc", "id", "ASC", ">"},
		{"online", "asc", "id", "DESC", "<"},
		{"os", "asc", "LOWER(COALESCE(os, ''))", "ASC", ">"},
		{"app_version", "desc", "LOWER(COALESCE(app_version, ''))", "DESC", "<"},
		{"created_at", "desc", "created_at", "DESC", "<"},
		{"last_seen_at", "asc", "COALESCE(last_seen_at, '-infinity'::timestamptz)", "ASC", ">"},
		{"device_id", "asc", "device_id", "ASC", ">"},
		{"unknown-field", "unknown-order", "id", "DESC", "<"},
	} {
		p := AdminListParams{Sort: tc.sort, Order: tc.order, AfterID: 32, OS: " Win ", Search: "Lab_!%", GroupID: 42}
		stmt := adminDeviceOrder(repo.adminQuery(context.Background(), p), p).Find(&[]models.Device{}).Statement
		sql := stmt.SQL.String()
		order := "ORDER BY " + tc.field + " " + tc.direction
		cursor := "id " + tc.comparison + " $"
		if tc.field != "id" {
			order += ", id " + tc.direction
			cursor = "(" + tc.field + ", id) " + tc.comparison + " (SELECT " + tc.field + ", id FROM devices WHERE id = $"
		}
		if !strings.Contains(sql, order) || !strings.Contains(sql, cursor) || strings.Contains(sql, "unknown-") ||
			!strings.Contains(sql, "LOWER(device_name) LIKE LOWER(") || !strings.Contains(sql, "LOWER(TRIM(COALESCE(os") ||
			!strings.Contains(sql, "device_group_members WHERE group_id = $") || !slices.Contains(stmt.Vars, any(uint(42))) ||
			!slices.Contains(stmt.Vars, any("%Lab!_!!!%%")) || !slices.Contains(stmt.Vars, any("windows")) {
			t.Fatalf("%s: unexpected statement %s %v", tc.sort, sql, stmt.Vars)
		}
	}
}

func TestAdminDeviceOSAliases(t *testing.T) {
	for raw, alias := range map[string]string{
		"WIN": "windows", "Windows": "win32", "MACOS": "darwin",
		"Darwin": "macos", "Android": "android", " Unknown ": "", "OtherOS": "otheros",
	} {
		if !slices.Contains(adminOSAliases(raw), alias) {
			t.Errorf("OS %q does not include %q", raw, alias)
		}
	}
}

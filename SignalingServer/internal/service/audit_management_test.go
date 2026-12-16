package service

import (
	"errors"
	"strings"
	"testing"
	"time"

	"quickdesk/signaling/internal/models"
)

func TestAuditCalendarRangeAndActor(t *testing.T) {
	db := managementDryDB(t)
	p := AuditListParams{DateFrom: "2026-12-15T16:00:00Z", DateBefore: "2026-12-16T16:00:00Z", Action: "user.update", AdminUsername: "#24"}
	q, err := auditFilters(db, p)
	if err != nil {
		t.Fatal(err)
	}
	stmt := q.Find(&[]models.AuditLog{}).Statement
	sql := stmt.SQL.String()
	for _, clause := range []string{"action =", "admin_id =", "created_at >=", "created_at < "} {
		if !strings.Contains(sql, clause) {
			t.Fatalf("missing %s in %s", clause, sql)
		}
	}
	start, end := stmt.Vars[2].(time.Time), stmt.Vars[3].(time.Time)
	if end.Sub(start) != 24*time.Hour {
		t.Fatal("single calendar day excluded")
	}
	legacy, err := auditFilters(db, AuditListParams{DateTo: p.DateBefore, AdminUsername: "operator"})
	if err != nil {
		t.Fatal(err)
	}
	sql = legacy.Find(&[]models.AuditLog{}).Statement.SQL.String()
	if !strings.Contains(sql, "created_at <=") || !strings.Contains(sql, "admin_users") {
		t.Fatalf("legacy filter invalid %s", sql)
	}
	for _, invalid := range []AuditListParams{{DateFrom: "invalid"}, {DateTo: "invalid"}, {DateBefore: p.DateFrom, DateTo: p.DateBefore}, {DateFrom: p.DateBefore, DateBefore: p.DateFrom}} {
		if _, err := auditFilters(db, invalid); !errors.Is(err, ErrAuditRange) {
			t.Fatalf("bad range was accepted: %#v", invalid)
		}
	}
}

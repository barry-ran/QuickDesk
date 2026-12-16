package service

import (
	"context"
	"database/sql"
	"errors"
	"slices"
	"testing"

	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/repository"

	"gorm.io/driver/postgres"
	"gorm.io/gorm"
	"gorm.io/gorm/logger"
)

type batchTestDB struct {
	gorm.ConnPool
	tx *batchTestTx
}

type batchTestTx struct {
	gorm.ConnPool
	calls []string
}

func (db *batchTestDB) BeginTx(context.Context, *sql.TxOptions) (gorm.ConnPool, error) {
	db.tx = &batchTestTx{}
	return db.tx, nil
}

func (tx *batchTestTx) Commit() error {
	tx.calls = append(tx.calls, "commit")
	return nil
}

func (tx *batchTestTx) Rollback() error {
	tx.calls = append(tx.calls, "rollback")
	return nil
}

func TestAdminDeviceBatchRollsBackBeforeReportingChanges(t *testing.T) {
	conn := &batchTestDB{}
	db, err := gorm.Open(postgres.New(postgres.Config{Conn: conn}), &gorm.Config{
		Logger: logger.Discard, SkipDefaultTransaction: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	ids := []string{"123456789", "234567890"}
	var missing, failWrite bool
	if err := db.Callback().Query().Replace("gorm:query", func(q *gorm.DB) {
		if _, ok := q.Statement.Clauses["FOR"]; !ok {
			t.Fatal("mutable target not locked")
		}
		switch dest := q.Statement.Dest.(type) {
		case *[]models.Device:
			*dest = []models.Device{{DeviceID: ids[0]}}
			if !missing {
				*dest = append(*dest, models.Device{DeviceID: ids[1]})
			}
		case *models.DeviceGroup:
			dest.ID = 1
		case *[]string:
			*dest = ids
		default:
			t.Fatalf("unexpected model %T", dest)
		}
	}); err != nil {
		t.Fatal(err)
	}
	write := func(q *gorm.DB) {
		tx := q.Statement.ConnPool.(*batchTestTx)
		tx.calls = append(tx.calls, q.Statement.Table)
		if failWrite && q.Statement.Table == "device_group_members" {
			q.AddError(errors.New("mock database write error"))
			return
		}
		q.RowsAffected = int64(len(ids))
	}
	if err := db.Callback().Update().Replace("gorm:update", write); err != nil {
		t.Fatal(err)
	}
	if err := db.Callback().Delete().Replace("gorm:delete", write); err != nil {
		t.Fatal(err)
	}
	if err := db.Callback().Create().Replace("gorm:create", write); err != nil {
		t.Fatal(err)
	}
	devices := NewDeviceService(repository.NewDeviceRepository(db), nil)
	groups := repository.NewDeviceGroupRepository(db)
	ctx := context.Background()
	missing = true
	if rows, err := devices.DeleteAdmin(ctx, ids); !errors.Is(err, gorm.ErrRecordNotFound) || rows != nil ||
		!slices.Equal(conn.tx.calls, []string{"rollback"}) {
		t.Fatalf("missing device: %v %v", err, conn.tx.calls)
	}
	missing, failWrite = false, true
	if rows, err := devices.DeleteAdmin(ctx, ids); err == nil || rows != nil ||
		!slices.Equal(conn.tx.calls, []string{"user_devices", "device_group_members", "rollback"}) {
		t.Fatalf("failed delete: %v %v", err, conn.tx.calls)
	}
	if err := groups.AddDevices(ctx, 1, ids); err == nil ||
		!slices.Equal(conn.tx.calls, []string{"device_group_members", "rollback"}) {
		t.Fatalf("failed group assignment: %v %v", err, conn.tx.calls)
	}
	failWrite = false
	if rows, err := devices.DeleteAdmin(ctx, ids); err != nil || len(rows) != 2 ||
		!slices.Equal(conn.tx.calls, []string{"user_devices", "device_group_members", "devices", "commit"}) {
		t.Fatalf("delete: %v %v", err, conn.tx.calls)
	}
}

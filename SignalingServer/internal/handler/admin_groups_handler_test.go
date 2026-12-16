package handler

import (
	"encoding/json"
	"errors"
	"net/http/httptest"
	"strings"
	"testing"

	"quickdesk/signaling/internal/service"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"
)

func TestGroupFailuresDoNotExposeDBDetails(t *testing.T) {
	for _, tc := range []struct {
		err    error
		status int
		code   string
	}{
		{service.ErrGroupName, 400, "GROUP_NAME_REQUIRED"},
		{service.ErrGroupLength, 400, "GROUP_FIELD_LENGTH"},
		{gorm.ErrDuplicatedKey, 409, "GROUP_NAME_EXISTS"},
		{gorm.ErrRecordNotFound, 404, ""},
		{errors.New("private database details"), 500, ""},
	} {
		recorder := httptest.NewRecorder()
		ctx, _ := gin.CreateTestContext(recorder)
		ctx.Request = httptest.NewRequest("PATCH", "/v1/admin/groups/4", nil)
		groupProblem(ctx, tc.err)
		var result map[string]any
		if err := json.Unmarshal(recorder.Body.Bytes(), &result); err != nil {
			t.Fatal(err)
		}
		if recorder.Code != tc.status || tc.code != "" && result["code"] != tc.code || strings.Contains(recorder.Body.String(), "private database details") {
			t.Fatalf("%v: status %d response %s", tc.err, recorder.Code, recorder.Body.String())
		}
	}
}

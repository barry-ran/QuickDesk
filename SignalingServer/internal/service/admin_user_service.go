package service

import (
	"context"
	"errors"
	"slices"
	"strings"

	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/repository"

	"golang.org/x/crypto/bcrypt"
	"gorm.io/gorm"
)

// AdminUserService handles business logic for admin users
type AdminUserService struct {
	repo *repository.AdminUserRepository
}

// NewAdminUserService creates a new AdminUserService
func NewAdminUserService(repo *repository.AdminUserRepository) *AdminUserService {
	return &AdminUserService{repo: repo}
}

// HashPassword hashes a password using bcrypt
func HashPassword(password string) (string, error) {
	bytes, err := bcrypt.GenerateFromPassword([]byte(password), bcrypt.DefaultCost)
	return string(bytes), err
}

// checkPasswordHash checks if a password matches a hash
func checkPasswordHash(password, hash string) bool {
	err := bcrypt.CompareHashAndPassword([]byte(hash), []byte(password))
	return err == nil
}

// ValidateCredentials validates admin credentials and returns the user if valid
func (s *AdminUserService) ValidateCredentials(ctx context.Context, username, password string) (*models.AdminUser, error) {
	user, err := s.repo.GetByUsername(ctx, username)
	if err != nil {
		return nil, errors.New("invalid credentials")
	}

	if !user.Status {
		return nil, errors.New("account is disabled")
	}

	if !checkPasswordHash(password, user.Password) {
		return nil, errors.New("invalid credentials")
	}

	return user, nil
}

func (s *AdminUserService) CompleteLogin(ctx context.Context, verified *models.AdminUser, issue func() error) error {
	return s.repo.CompleteLogin(ctx, verified.ID, func(current *models.AdminUser) error {
		if !current.Status || current.Username != verified.Username || current.Role != verified.Role ||
			current.Password != verified.Password || current.TOTPEnabled != verified.TOTPEnabled ||
			current.TOTPSecret != verified.TOTPSecret {
			return ErrAdminForbidden
		}
		*verified = *current
		return issue()
	})
}

var (
	ErrAdminForbidden = errors.New("an active super administrator is required")
	ErrLastSuperAdmin = errors.New("one active super administrator must remain")
	ErrAdminConflict  = errors.New("username already exists")
	ErrAdminInput     = errors.New("invalid administrator input")
)

// AdminAccounts is a transaction-scoped writer. The caller and the set of
// enabled super administrators stay locked until the mutation completes.
type AdminAccounts struct {
	repo      *repository.AdminUserRepository
	lastSuper uint
}

func (s *AdminUserService) Manage(ctx context.Context, actor uint, change func(*AdminAccounts) error) error {
	return s.repo.Manage(ctx, func(repo *repository.AdminUserRepository, enabled []uint) error {
		if actor == 0 || !slices.Contains(enabled, actor) {
			return ErrAdminForbidden
		}
		accounts := &AdminAccounts{repo: repo}
		if len(enabled) == 1 {
			accounts.lastSuper = enabled[0]
		}
		return change(accounts)
	})
}

func (s *AdminAccounts) checkUsername(ctx context.Context, username string, except uint) error {
	if strings.TrimSpace(username) != username || username == "" {
		return ErrAdminInput
	}
	existing, err := s.repo.GetByUsername(ctx, username)
	if errors.Is(err, gorm.ErrRecordNotFound) {
		return nil
	}
	if err != nil {
		return err
	}
	if existing.ID != except {
		return ErrAdminConflict
	}
	return nil
}

// CreateAdminUser creates a new admin user
func (s *AdminAccounts) CreateAdminUser(ctx context.Context, req *models.CreateAdminUserRequest) (*models.AdminUser, error) {
	if err := s.checkUsername(ctx, req.Username, 0); err != nil {
		return nil, err
	}
	if len(req.Password) > 72 {
		return nil, ErrAdminInput
	}
	hashedPassword, err := HashPassword(req.Password)
	if err != nil {
		return nil, err
	}

	role := req.Role
	if role == "" {
		role = "admin"
	}

	user := &models.AdminUser{
		Username: req.Username,
		Password: hashedPassword,
		Email:    strings.TrimSpace(req.Email),
		Role:     role,
		Status:   true,
	}

	if err := s.repo.Create(ctx, user); err != nil {
		return nil, err
	}

	return user, nil
}

// GetAdminUserByID gets an admin user by ID
func (s *AdminUserService) GetAdminUserByID(ctx context.Context, id uint) (*models.AdminUser, error) {
	return s.repo.GetByID(ctx, id)
}

// GetAdminUserByUsername gets an admin user by username
func (s *AdminUserService) GetAdminUserByUsername(ctx context.Context, username string) (*models.AdminUser, error) {
	return s.repo.GetByUsername(ctx, username)
}

// GetAllAdminUsers gets all admin users
func (s *AdminUserService) GetAllAdminUsers(ctx context.Context) ([]models.AdminUser, error) {
	return s.repo.GetAll(ctx)
}

// UpdateAdminUser reports whether active sessions must be revoked.
func (s *AdminAccounts) UpdateAdminUser(ctx context.Context, id uint, req *models.UpdateAdminUserRequest) (*models.AdminUser, bool, error) {
	user, err := s.repo.GetForUpdate(ctx, id)
	if err != nil {
		return nil, false, err
	}
	previousRole := user.Role
	if req.Role != "" {
		user.Role = req.Role
	}
	if req.Status != nil {
		user.Status = *req.Status
	}
	if id == s.lastSuper && (user.Role != "super_admin" || !user.Status) {
		return nil, false, ErrLastSuperAdmin
	}
	if req.Username != "" && req.Username != user.Username {
		if err = s.checkUsername(ctx, req.Username, id); err != nil {
			return nil, false, err
		}
		user.Username = req.Username
	}
	if req.Password != "" {
		if len(req.Password) > 72 {
			return nil, false, ErrAdminInput
		}
		user.Password, err = HashPassword(req.Password)
		if err != nil {
			return nil, false, err
		}
	}
	if req.Email != nil {
		user.Email = strings.TrimSpace(*req.Email)
	}
	if err = s.repo.Update(ctx, user); err != nil {
		return nil, false, err
	}
	revoke := req.Password != "" || !user.Status || previousRole != user.Role
	return user, revoke, nil
}

func (s *AdminAccounts) DeleteAdminUser(ctx context.Context, id uint) error {
	if id == s.lastSuper {
		return ErrLastSuperAdmin
	}
	return s.repo.Delete(ctx, id)
}

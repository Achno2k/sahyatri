package auth

import (
	"context"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/Achno2k/sahyatri/backend/internal/platform/db"
	"github.com/Achno2k/sahyatri/backend/internal/platform/db/dbq"
)

// OtpLimitCheck decides whether a send is allowed, given sends in the last hour and the latest send time.
type OtpLimitCheck func(phoneSends int64, lastAt time.Time, ipSends int64) error

// Login is a signed-in user and their new session.
type Login struct {
	User    dbq.User
	Session dbq.Session
}

// Repo is the auth store. Methods that consume an OTP commit the attempt count even when the code is wrong.
type Repo interface {
	CreateOtp(ctx context.Context, c dbq.InsertOtpChallengeParams, check OtpLimitCheck) error
	UserByPhone(ctx context.Context, phone string) (dbq.User, bool, error)
	// LoginPhone consumes a login OTP and returns the phone's user (created on first login) with a new session.
	LoginPhone(ctx context.Context, phone, codeHash string, platform dbq.SessionPlatform, refreshHash string) (Login, error)
	// LoginIdentity returns the identity's user (created on first login) with a new session.
	LoginIdentity(ctx context.Context, provider dbq.AuthProvider, uid, name string, platform dbq.SessionPlatform, refreshHash string) (Login, error)
	// LinkPhone consumes a link_phone OTP and sets the verified phone on userID.
	LinkPhone(ctx context.Context, userID uuid.UUID, phone, codeHash string) (dbq.User, error)
	// Refresh rotates oldHash to newHash and slides the session expiry.
	Refresh(ctx context.Context, oldHash, newHash string) (dbq.Session, error)
	Logout(ctx context.Context, userID, sessionID uuid.UUID) error
	LogoutAll(ctx context.Context, userID uuid.UUID) error
}

type pgRepo struct{ pool *pgxpool.Pool }

func NewRepo(pool *pgxpool.Pool) Repo { return pgRepo{pool} }

func (r pgRepo) CreateOtp(ctx context.Context, c dbq.InsertOtpChallengeParams, check OtpLimitCheck) error {
	return db.Tx(ctx, r.pool, func(tx pgx.Tx) error {
		q := dbq.New(tx)
		if err := q.LockOtpPhone(ctx, c.Phone); err != nil {
			return err
		}
		st, err := q.OtpPhoneStats(ctx, c.Phone)
		if err != nil {
			return err
		}
		var ipSends int64
		if c.RequestIp != nil {
			if err := q.LockOtpIP(ctx, *c.RequestIp); err != nil {
				return err
			}
			if ipSends, err = q.OtpIPSends(ctx, c.RequestIp); err != nil {
				return err
			}
		}
		if err := check(st.Sends, st.LastAt, ipSends); err != nil {
			return err
		}
		return q.InsertOtpChallenge(ctx, c)
	})
}

func (r pgRepo) UserByPhone(ctx context.Context, phone string) (dbq.User, bool, error) {
	u, err := dbq.New(r.pool).GetUserByPhone(ctx, &phone)
	if db.IsNoRows(err) {
		return u, false, nil
	}
	return u, err == nil, err
}

// consume checks the code against the latest challenge. It returns an OTP error (not a failure of the transaction).
func consume(ctx context.Context, q *dbq.Queries, phone string, purpose dbq.OtpPurpose, codeHash string) (otpErr, err error) {
	row, err := q.ConsumeOtp(ctx, dbq.ConsumeOtpParams{Hash: codeHash, Phone: phone, Purpose: purpose})
	switch {
	case db.IsNoRows(err):
		return errOtpExpired, nil
	case err != nil:
		return nil, err
	case !row.Ok && row.Attempts >= 5:
		return errOtpExpired, nil
	case !row.Ok:
		return errOtpInvalid(row.Attempts), nil
	}
	return nil, nil
}

// otpTx runs fn after a successful consume. A wrong code commits the attempt and returns the OTP error.
func (r pgRepo) otpTx(ctx context.Context, phone string, purpose dbq.OtpPurpose, codeHash string, fn func(q *dbq.Queries) error) error {
	var otpErr error
	err := db.Tx(ctx, r.pool, func(tx pgx.Tx) error {
		q := dbq.New(tx)
		var err error
		if otpErr, err = consume(ctx, q, phone, purpose, codeHash); err != nil || otpErr != nil {
			return err
		}
		return fn(q)
	})
	if err != nil {
		return err
	}
	return otpErr
}

func newSession(ctx context.Context, q *dbq.Queries, userID uuid.UUID, platform dbq.SessionPlatform, refreshHash string) (dbq.Session, error) {
	s, err := q.CreateSession(ctx, dbq.CreateSessionParams{ID: uuid.Must(uuid.NewV7()), UserID: userID, Platform: platform})
	if err != nil {
		return s, err
	}
	return s, q.InsertRefreshToken(ctx, dbq.InsertRefreshTokenParams{ID: uuid.Must(uuid.NewV7()), SessionID: s.ID, TokenHash: refreshHash})
}

func phoneTaken(err error) error {
	if db.IsUniqueViolation(err, "users_phone_key") {
		return errPhoneTaken
	}
	return err
}

func (r pgRepo) LoginPhone(ctx context.Context, phone, codeHash string, platform dbq.SessionPlatform, refreshHash string) (Login, error) {
	var out Login
	err := r.otpTx(ctx, phone, dbq.OtpPurposeLogin, codeHash, func(q *dbq.Queries) error {
		u, err := q.GetUserByPhone(ctx, &phone)
		if db.IsNoRows(err) {
			now := time.Now()
			u, err = q.CreateUser(ctx, dbq.CreateUserParams{ID: uuid.Must(uuid.NewV7()), Phone: &phone, PhoneVerifiedAt: &now})
			err = phoneTaken(err)
		}
		if err != nil {
			return err
		}
		if u.DeletedAt != nil {
			return errAccountDeleted
		}
		out.User = u
		out.Session, err = newSession(ctx, q, u.ID, platform, refreshHash)
		return err
	})
	return out, err
}

func (r pgRepo) LoginIdentity(ctx context.Context, provider dbq.AuthProvider, uid, name string, platform dbq.SessionPlatform, refreshHash string) (Login, error) {
	var out Login
	login := func() error {
		return db.Tx(ctx, r.pool, func(tx pgx.Tx) error {
			q := dbq.New(tx)
			u, err := q.GetUserByIdentity(ctx, dbq.GetUserByIdentityParams{Provider: provider, ProviderUid: uid})
			if db.IsNoRows(err) {
				if u, err = q.CreateUser(ctx, dbq.CreateUserParams{ID: uuid.Must(uuid.NewV7()), Name: name}); err != nil {
					return err
				}
				err = q.InsertIdentity(ctx, dbq.InsertIdentityParams{ID: uuid.Must(uuid.NewV7()), UserID: u.ID, Provider: provider, ProviderUid: uid})
			}
			if err != nil {
				return err
			}
			if u.DeletedAt != nil {
				return errAccountDeleted
			}
			out.User = u
			out.Session, err = newSession(ctx, q, u.ID, platform, refreshHash)
			return err
		})
	}
	err := login()
	if db.IsUniqueViolation(err, "auth_identities_provider_provider_uid_key") {
		err = login() // a concurrent first sign-in created the identity; this time it is found
	}
	return out, err
}

func (r pgRepo) LinkPhone(ctx context.Context, userID uuid.UUID, phone, codeHash string) (dbq.User, error) {
	var out dbq.User
	err := r.otpTx(ctx, phone, dbq.OtpPurposeLinkPhone, codeHash, func(q *dbq.Queries) error {
		u, err := q.SetUserPhone(ctx, dbq.SetUserPhoneParams{ID: userID, Phone: &phone})
		if db.IsNoRows(err) {
			return errAccountDeleted
		}
		out = u
		return phoneTaken(err)
	})
	return out, err
}

func (r pgRepo) Refresh(ctx context.Context, oldHash, newHash string) (dbq.Session, error) {
	var out dbq.Session
	var refreshErr error // committed outcomes that are still a 401 (reuse revokes the session)
	err := db.Tx(ctx, r.pool, func(tx pgx.Tx) error {
		q := dbq.New(tx)
		sid, err := q.GetRefreshTokenSession(ctx, oldHash)
		if db.IsNoRows(err) {
			refreshErr = errRefresh
			return nil
		}
		if err != nil {
			return err
		}
		s, err := q.LockSession(ctx, sid)
		if err != nil {
			return err
		}
		if s.RevokedAt != nil || !s.ExpiresAt.After(time.Now()) {
			refreshErr = errRefresh
			return nil
		}
		// Read the token after the session lock so a concurrent rotation is seen.
		t, err := q.GetRefreshTokenState(ctx, oldHash)
		if err != nil {
			return err
		}
		switch {
		case t.ConsumedAt == nil:
			err = q.ConsumeRefreshToken(ctx, t.ID)
		case t.InRetryWindow && !t.RetryUsed:
			err = q.UseRefreshRetry(ctx, t.ID)
		default:
			refreshErr = errRefresh
			return q.RevokeSession(ctx, dbq.RevokeSessionParams{ID: s.ID, UserID: s.UserID})
		}
		if err != nil {
			return err
		}
		if err := q.InsertRefreshToken(ctx, dbq.InsertRefreshTokenParams{ID: uuid.Must(uuid.NewV7()), SessionID: s.ID, TokenHash: newHash}); err != nil {
			return err
		}
		out, err = q.SlideSession(ctx, s.ID)
		return err
	})
	if err != nil {
		return out, err
	}
	return out, refreshErr
}

func (r pgRepo) Logout(ctx context.Context, userID, sessionID uuid.UUID) error {
	return dbq.New(r.pool).RevokeSession(ctx, dbq.RevokeSessionParams{ID: sessionID, UserID: userID})
}

func (r pgRepo) LogoutAll(ctx context.Context, userID uuid.UUID) error {
	return dbq.New(r.pool).RevokeUserSessions(ctx, userID)
}

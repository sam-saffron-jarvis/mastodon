# frozen_string_literal: true

module NativeSuggestionsAuth
  # User can be read by locale/sign-in callbacks before require_not_suspended!
  # or require_user! run. Don't bring their account or 2FA policy reads forward
  # to the User lookup (or, worse, to throttling).
  module OwnerReads
    def account
      associated = association(:account)
      return super if associated.loaded? || account_id.nil?

      rows = NativeSuggestionsAuth.read(Account, NativeSuggestionsAuthQueries::OwnerAccount, id: account_id)
      return super unless rows

      NativeApiAuth.preload(self, :account, NativeApiAuth.instantiate(Account, rows.first&.attributes))
      super
    end

    def two_factor_enabled?
      return true if otp_required_for_login?

      credentials = association(:webauthn_credentials)
      return super if credentials.loaded? || credentials.target.any?

      rows = NativeSuggestionsAuth.read(WebauthnCredential, NativeSuggestionsAuthQueries::OwnerWebauthn, id:)
      rows ? rows.first.has_credentials : super
    end

    def role
      return super if role_id && association(:role).loaded?

      rows = NativeSuggestionsAuth.read(UserRole, NativeSuggestionsAuthQueries::OwnerRole, id: role_id || UserRole::EVERYONE_ROLE_ID)
      return super unless rows

      found = NativeApiAuth.instantiate(UserRole, rows.first&.attributes)
      if role_id
        NativeApiAuth.preload(self, :role, found)
        super
      else
        # Absent Everyone is created only on the actual stock role access.
        found || NativeApiAuth.status_create_everyone_role
      end
    end
  end
  private_constant :OwnerReads

  module_function

  def owner(id)
    raise Mastodon::Persistence::RecordNotFound unless id

    rows = read(User, NativeSuggestionsAuthQueries::Owner, id:)
    return unless rows

    row = rows.first
    raise Mastodon::Persistence::RecordNotFound unless row

    NativeApiAuth.instantiate(User, row.attributes).extend(OwnerReads)
  end

  def read(model, query, **binds)
    return unless NativeApiAuth.status_create_owner_connection?

    HomeTimelineDatabase.read_status_creation(model) { |db| [query.call(db, **binds)] }
  end
end

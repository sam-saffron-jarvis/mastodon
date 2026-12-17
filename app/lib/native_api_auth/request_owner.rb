# frozen_string_literal: true

module NativeApiAuth
  # The throttle snapshot belongs to the token only. The controller reads
  # the owner, including suspension and 2FA state, at authorization time.
  module RequestOwner
    def self.fetch(id, lazy_everyone:)
      raise Mastodon::Persistence::RecordNotFound unless id
      return User.find(id) unless NativeApiAuth.status_create_owner_connection?

      # Only an unavailable reader may fall back. A successful miss is final.
      result = HomeTimelineDatabase.read_status_creation do |db|
        [NativeApiAuthQueries::StatusCreateOwner.call(db, owner_id: id)]
      end
      return User.find(id) unless result
      raise Mastodon::Persistence::RecordNotFound unless result.first

      from_row(result.first, direct: true, lazy_everyone:)
    end

    def self.from_row(row, direct:, lazy_everyone:)
      user = NativeApiAuth.instantiate(User, row.user_attributes)
      user.preload_account(NativeApiAuth.instantiate(Account, row.account_attributes))
      role = NativeApiAuth.instantiate(UserRole, row.role_attributes)
      if user.role_id
        user.preload_role(role)
      elsif role || direct || lazy_everyone
        user.default_role_source = DefaultRole.new(role, lazy_everyone)
      end
      user.preload_security_keys(Array(row.webauthn_credentials).map { |key| NativeApiAuth.instantiate(WebauthnCredential, key) })
      user
    end

    # A missing Everyone can trigger a write. Keep that effect on the first
    # actual role read. Write paths must keep consulting the current writer
    # when the owner query did not include an existing role.
    class DefaultRole
      def initialize(role, lazy_everyone)
        @role = role
        @lazy_everyone = lazy_everyone
      end

      def everyone
        return @role if @role
        return NativeApiAuth.status_create_everyone_role if @lazy_everyone

        @role = NativeApiAuth.everyone_role
      end
    end
    private_constant :DefaultRole
  end
end

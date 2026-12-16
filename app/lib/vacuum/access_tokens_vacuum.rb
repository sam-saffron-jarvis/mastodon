# frozen_string_literal: true

class Vacuum::AccessTokensVacuum
  def perform
    OAuthTokens::Retention.purge
    Doorkeeper::AccessGrant.purge_expired_and_revoked
  end
end

# frozen_string_literal: true

class Vacuum::AccessTokensVacuum
  def perform
    Doorkeeper::AccessToken.purge_expired_and_revoked
    Doorkeeper::AccessGrant.purge_expired_and_revoked
  end
end

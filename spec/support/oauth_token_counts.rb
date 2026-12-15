# frozen_string_literal: true

# Check stored rows independently of the application lookup and revocation code.
module OAuthTokenCounts
  def self.active_for(owner_id)
    ApplicationRecord.with_connection do |connection|
      connection.raw_connection.exec_params('SELECT COUNT(*) FROM oauth_access_tokens WHERE resource_owner_id = $1 AND revoked_at IS NULL', [owner_id]).getvalue(0, 0).to_i
    end
  end

  def self.for_application(owner_id, application_id)
    ApplicationRecord.with_connection do |connection|
      connection.raw_connection.exec_params('SELECT COUNT(*) FROM oauth_access_tokens WHERE resource_owner_id = $1 AND application_id = $2', [owner_id, application_id]).getvalue(0, 0).to_i
    end
  end
end

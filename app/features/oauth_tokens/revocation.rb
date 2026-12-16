# frozen_string_literal: true

module OAuthTokens::Revocation
  extend Redisable

  BATCH_SIZE = 1_000

  # Move backwards so tokens created after the password change do not enter
  # later batches. Only rows returned by the write have their effects applied.
  def self.for_owner!(owner_id)
    before_id = nil
    loop do
      ids = Doorkeeper::AccessToken.write do |db|
        Queries::RevokeForOwner.call(db, resource_owner_id: owner_id, before_id:, now: Time.now.utc, batch_size: BATCH_SIZE)
      end
      break if ids.empty?

      before_id = ids.min
      Web::PushSubscription.delete_for_tokens(ids)
      disconnect(ids)
      break if ids.size < BATCH_SIZE
    end
  end

  # Application-wide deletion and user-specific unauthorization disconnect
  # clients before the existing deletion/revocation path changes the rows.
  def self.disconnect_for_application(application_id, resource_owner:)
    query = Queries::StreamingIds
    binds = { application_id:, limit: BATCH_SIZE }
    binds[:resource_owner_id] = resource_owner.id if resource_owner
    loop do
      parts = []
      parts << :owner if resource_owner
      parts << :after if binds.key?(:after_id)
      ids = Doorkeeper::AccessToken.read { |db| query.variant(*parts).call(db, **binds) }
      break if ids.empty?

      disconnect(ids)
      break if ids.size < BATCH_SIZE

      binds[:after_id] = ids.last
    end
  end

  def self.disconnect(ids)
    payload = { event: :kill }.to_json
    redis.pipelined do |pipeline|
      ids.each { |id| pipeline.publish("timeline:access_token:#{id}", payload) }
    end
  end
  private_class_method :disconnect
end

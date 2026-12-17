# frozen_string_literal: true

module BrowserSessions
  extend Redisable

  DEFAULT_SCOPES = %w(read write follow).freeze

  def self.activate(user_id, user_agent:, ip:)
    session_id = SecureRandom.hex
    UserSecurity.with_lock(user_id) do |db, transaction|
      token = issue_token!(user_id)
      Mastodon::Persistence.with_pg_errors do
        SessionActivationQueries::Insert.call(db, user_id:, session_id:, user_agent: user_agent || '', ip:,
                                              access_token_id: token.id, web_push_subscription_id: nil,
                                              created_at: Time.current.floor(6), updated_at: Time.current.floor(6))
      end
      keep = Rails.configuration.x.max_session_activations.to_i
      revoke_selected(db, transaction, SessionActivationQueries::BeyondUserLimit.call(db, user_id:, keep:))
    end
    session_id
  end

  def self.issue_token!(user_id)
    Doorkeeper::AccessToken.create!(
      application_id: Doorkeeper::Application.web_app&.id,
      resource_owner_id: user_id,
      scopes: DEFAULT_SCOPES.join(' '),
      expires_in: Doorkeeper.configuration.access_token_expires_in,
      use_refresh_token: Doorkeeper.configuration.refresh_token_enabled?
    )
  end

  def self.record_activity(session)
    persist_activity(session, ip: nil, replace_ip: false)
  end

  def self.observe_ip(session, ip)
    persist_activity(session, ip:, replace_ip: true)
  end

  def self.replace_push_subscription!(activation, endpoint:, key_auth:, key_p256dh:, standard:, data:)
    id = activation.id
    user_id = activation.user_id
    subscription, activity_time = Qsql.source.transaction(connection_owner: ApplicationRecord, requires_new: true) do |db|
      session = SessionActivationQueries::LockForPushReplacement.call(db, id:, user_id:)
      raise Mastodon::Persistence::RecordNotFound unless session&.access_token_id

      # Take locks in the same order as revocation: session, then access token.
      created = Web::PushSubscription.create!(user_id:, access_token_id: session.access_token_id, endpoint:, key_auth:, key_p256dh:, standard:, data:)
      result = SessionActivationQueries::SetPushSubscription.call(db, id:, user_id:, access_token_id: session.access_token_id, subscription_id: created.id, attached_at: Time.current.floor(6))
      raise Mastodon::Persistence::RecordNotFound unless result

      if session.web_push_subscription_id
        SessionActivationQueries::DestroyOwnedSubscription.call(db, subscription_id: session.web_push_subscription_id, user_id:)
      end
      [created, result.updated_at]
    end

    activation.web_push_subscription_id = subscription.id
    activation.updated_at = activity_time
    subscription
  end

  def self.revoke_cookie(session_id)
    return if session_id.blank?

    revoke_matching(SessionActivationQueries::RevocationByCookie, session_id:)
  end

  def self.revoke_owned!(user_id, id)
    activation_id = Integer(id.to_s, 10, exception: false)
    return if activation_id&.between?(1, (2**63) - 1) && revoke_owned(user_id, activation_id).positive?

    raise Mastodon::Persistence::RecordNotFound, "Couldn't find SessionActivation with 'id'=#{id.inspect}"
  end

  def self.revoke_owned(user_id, id)
    revoke_matching(SessionActivationQueries::OwnedRevocationById, user_id:, id:)
  end

  def self.revoke_all(user_id)
    return 0 unless user_id

    UserSecurity.with_lock(user_id) do |db, transaction|
      revoke_for_locked_user(db, transaction, user_id)
    end
  end

  def self.revoke_for_locked_user(db, transaction, user_id)
    revoke_selected(db, transaction, SessionActivationQueries::AllUserRevocations.call(db, user_id:))
  end

  def self.revoke_others(user_id, session_id)
    UserSecurity.with_lock(user_id) do |db, transaction|
      revoke_selected(db, transaction, SessionActivationQueries::OtherUserRevocations.call(db, user_id:, session_id:))
    end
  end

  def self.revoke_expired(before:)
    each_cleanup_batch(SessionActivationQueries::ExpiredBatch, cutoff: before) do |db, transaction, batch|
      revoke_selected(db, transaction, batch, inactive_before: before)
    end
  end

  def self.erase_expired_ips(before:)
    each_cleanup_batch(SessionActivationQueries::IpErasureBatch, cutoff: before) do |db, _transaction, batch|
      SessionActivationQueries::UpdateIpNullByIds.call(db, ids: batch.map(&:id), cutoff: before)
    end
  end

  def self.persist_activity(session, ip:, replace_ip:)
    row = Mastodon::Persistence.with_pg_errors do
      Qsql.source.with(connection_owner: ApplicationRecord) do |db|
        SessionActivationQueries::RecordActivity.call(db, id: session.id, user_id: session.user_id, ip:, replace_ip:, observed_at: Time.current.floor(6))
      end
    end
    return false unless row

    session.ip = row.ip
    session.updated_at = row.updated_at
    true
  end
  private_class_method :persist_activity

  def self.each_cleanup_batch(query, cutoff:)
    max_id = (2**63) - 1
    loop do
      next_id = Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, transaction|
        batch = query.call(db, cutoff:, max_id:)
        unless batch.empty?
          yield db, transaction, batch
          batch.last.id - 1
        end
      end
      break unless next_id

      max_id = next_id
    end
  end
  private_class_method :each_cleanup_batch

  def self.revoke_matching(query, **binds)
    Qsql.source.transaction(connection_owner: ApplicationRecord) do |db, transaction|
      revoke_selected(db, transaction, query.call(db, **binds))
    end
  end
  private_class_method :revoke_matching

  # DELETE locks and rechecks ownership (and inactivity for cleanup). Only rows
  # actually removed drive token/subscription cleanup and the streaming disconnect.
  def self.revoke_selected(db, transaction, activations, inactive_before: nil)
    return 0 if activations.empty?

    rows = SessionActivationQueries::DestroySelected.call(db, ids: activations.map(&:id), user_ids: activations.map(&:user_id), inactive_before:)
    token_ids = rows.filter_map do |row|
      if row.web_push_subscription_id
        SessionActivationQueries::DestroyOwnedSubscription.call(db, subscription_id: row.web_push_subscription_id, user_id: row.user_id)
      end
      if row.access_token_id
        SessionActivationQueries::DestroyOwnedToken.call(db, token_id: row.access_token_id, user_id: row.user_id)
      end
    end

    if token_ids.any?
      transaction.after_commit do
        payload = { event: :kill }.to_json
        token_ids.each { |token_id| redis.publish("timeline:access_token:#{token_id}", payload) }
      end
    end
    rows.size
  end
  private_class_method :revoke_selected
end

# frozen_string_literal: true

module NativeFederationRead
  Queries = NativeFederationReadQueries
  OutboxPage = Data.define(:statuses, :self_replies)

  module_function

  def enabled?(request, endpoint, params)
    request.get? && request.headers['X-Qsql-Native'] == '1' && !DatabaseHelper.replica_enabled? &&
      (endpoint == :webfinger || request.format.json?) && params.keys.all? { |key| key.is_a?(String) }
  end

  def instrument(endpoint)
    ActiveSupport::Notifications.instrument('native.federation_read', endpoint:) do |event|
      result = yield
      event[:path] = result.nil? ? :fallback : :native
      result
    end
  end

  def local_actor(identifier, username: false)
    if username
      return unless identifier.is_a?(String) && identifier.match?(/\A[A-Za-z0-9_]{1,64}\z/)
      return if [Account::INSTANCE_ACTOR_USERNAME, Rails.configuration.x.local_domain].any? { |name| identifier.casecmp?(name) }
    else
      identifier = integer(identifier)
      return unless identifier&.positive?
    end

    row = Qsql.with do |db|
      if username
        Queries::ActorByUsername.call(db, username: identifier.downcase)
      else
        Queries::ActorById.call(db, id: identifier)
      end
    end
    return :missing unless row
    # Older installations can retain a previous domain as the instance actor's username.
    return if row.actor_id == Account::INSTANCE_ACTOR_ID

    actor = instantiate(Account, row.actor)
    preload(actor, :user, instantiate(User, row.owner))
    preload(actor, :deletion_request, instantiate(AccountDeletionRequest, row.deletion_request))
    preload(actor, :account_stat, instantiate(AccountStat, row.counters))
    actor
  end

  def status(identifier, account)
    id = integer(identifier)
    return unless id&.positive? && account.local?

    row = Qsql.with { |db| Queries::Status.call(db, account_id: account.id, id:) }
    return :missing unless row

    instantiate(Status, row.status_attributes).tap do |status|
      preload(status, :account, account)
      preload(status, :quote, instantiate(Quote, row.quote_attributes))
    end
  end

  def public_outbox(owner, limit, params)
    return OutboxPage.new([], {}) if owner.unavailable?
    return unless %i(max_id min_id since_id).all? { |key| params[key].blank? || integer(params[key]) }

    min = integer(params[:min_id])
    after = min || integer(params[:since_id])
    before = integer(params[:max_id])
    parts = min ? [] : [:descending]
    binds = { account_id: owner.id, limit:, self_replies_limit: ActivityPub::NoteSerializer::SELF_REPLIES_LIMIT }
    if before
      parts << :before
      binds[:before_id] = before
    end
    if after
      parts << :after
      binds[:after_id] = after
    end
    rows = Qsql.with { |db| Queries::PublicOutbox.variant(*parts).call(db, **binds) }
    rows.reverse! if min
    self_replies = {}
    statuses = rows.map do |row|
      self_replies[row.id] = row.self_replies if row.self_replies
      instantiate(Status, row.status_attributes)
    end
    OutboxPage.new(statuses, self_replies)
  end

  def integer(value)
    return value if value.is_a?(Integer) && value.between?(-(2**63), (2**63) - 1)
    return unless value.is_a?(String) && value.match?(/\A-?\d{1,19}\z/)

    number = value.to_i
    number if number.between?(-(2**63), (2**63) - 1)
  end

  def instantiate(model, attributes)
    model.instantiate(attributes.except(*model.ignored_columns)) if attributes
  end

  def preload(owner, name, target)
    association = owner.association(name)
    association.set_inverse_instance(target) if target
    association.target = target
  end
end

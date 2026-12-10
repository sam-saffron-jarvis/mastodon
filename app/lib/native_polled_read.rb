# frozen_string_literal: true

module NativePolledRead
  Queries = NativePolledReadQueries

  module_function

  def grouped_unread_connection?(account)
    return false unless account.instance_of?(Account) && account.persisted? && account.local? && ActiveRecord.query_transformers.empty?
    return false if account.association_cached?(:notifications)

    pool = ApplicationRecord.connection_pool
    [Notification, Account].all? do |model|
      model.connection_pool.equal?(pool) && !model.current_scope && !model.global_current_scope && !model.default_scopes?
    end
  end

  def grouped_unread_marker(user_id)
    HomeTimelineDatabase.read_status_creation(ApplicationRecord) { |db| [NativeMarkerQueries::Notification.call(db, user_id:)] }
  end

  def grouped_unread(account_id, marker, limit:)
    return unless limit.positive? && (marker.nil? || marker.is_a?(Integer))

    HomeTimelineDatabase.read_status_creation(Notification) do |db|
      Queries::DefaultGroupedUnread.call(db, account_id:, marker:, limit:)
    end
  end

  def unread(user, params:, limit:, grouped:, include_filtered:)
    grouped_types = params[:grouped_types] if grouped
    return if grouped_types.present? && !(grouped_types.is_a?(Array) && grouped_types.all?(String))

    sender = params[:account_id].presence unless grouped
    if sender && !(sender.is_a?(String) && sender.match?(/\A[1-9]\d{0,18}\z/) && sender.to_i < 2**63)
      return
    end

    types = Array(params[:types])
    types = types.empty? ? Notification::TYPES.dup : types.map(&:to_sym) & Notification::TYPES
    types -= Array(params[:exclude_types]).map(&:to_sym)
    return { count: 0 } if limit.zero? || types.empty?

    binds = { account_id: user.account_id, user_id: user.id, from_account_id: sender&.to_i,
              include_filtered: include_filtered || !sender.nil?, types: (types.map(&:to_s) unless types.size == Notification::TYPES.size), limit: }
    if grouped
      binds[:grouped_types] = (grouped_types.map(&:to_sym) & Notification::Groups::GROUPABLE_NOTIFICATION_TYPES).map(&:to_s) if grouped_types.present?
      binds[:grouped_types] ||= nil
    end
    statement = grouped ? Queries::GroupedUnread : Queries::Unread
    { count: Qsql.with { |db| statement.call(db, **binds) } }
  end

  def account(id, viewer_id:, require_functional_target:, source: Qsql.source)
    use_noindex_default = false
    payload = source.with(connection_owner: Account) do |db|
      if source.equal?(HomeTimelineDatabase)
        profile = NativeTimelineAccountQueries::SingleProfile.call(db, id:, viewer_id:, include_email_subscriptions: Rails.application.config.x.email_subscriptions)
        next :missing unless profile

        accounts = NativeTimeline::Accounts.from_single_profile(profile, viewer_id)
      else
        accounts = NativeTimeline::Accounts.new(db, [id], viewer_id)
      end
      row = accounts[id]
      next :missing if !row || row.requested_deletion_at || (require_functional_target && row.local? && (row.user_approved == false || row.user_confirmed_at.nil?))

      # Let the stock serializer handle nested moves and bootstrap Everyone
      # at the same point as before if there is no role to render.
      next if row.moved? || (row.local? && !row.unavailable? && row.user_id && row.role_id.nil?)

      render_loaded_account(db, accounts, id).tap do |result|
        use_noindex_default = result && row.local? && row.user_id && row.preference('noindex', nil).nil?
      end
    end
    return payload unless payload.is_a?(Hash)

    # Use the same cached defaults as the stock serializer. Do not acquire
    # another database handle while the account projection is still leased.
    return if Rails.application.config.x.email_subscriptions && Setting['email_subscriptions', source:]

    payload[:noindex] = Setting['noindex', source:] if use_noindex_default
    payload
  end

  def lookup(handle, viewer_id:, configuration:)
    return unless handle.is_a?(String) && handle.bytesize <= 512 && !handle.blank?

    username, domain = handle.strip.sub(/\A@/, '').split('@')
    domain = TagManager.instance.local_domain?(domain) ? nil : TagManager.instance.normalize_domain(domain)
    return if !username || domain == 'handle.invalid' || configuration.send(:domain_not_allowed?, domain)

    Qsql.with do |db|
      row = Queries::AccountByHandle.call(db, username: username.downcase, domain: domain&.downcase)
      next :missing if !row || row.requested_deletion_at

      render_account(db, row.id, viewer_id)
    end
  rescue Addressable::URI::InvalidURIError
    nil
  end

  def credentials(user)
    account = user.account
    Qsql.with do |db|
      follow_requests = nil
      payload = render_account(db, account.id, account.id) do |batch|
        follow_requests = batch.call(Queries::FollowRequests, account_id: account.id)
      end
      next unless payload

      association_keys = %i(moved emojis roles fields)
      associations = payload.extract!(*association_keys)
      payload[:source] = {
        privacy: user.setting_default_privacy, sensitive: user.setting_default_sensitive,
        language: user.setting_default_language, note: account.note, fields: account.fields.map(&:to_h),
        follow_requests_count: follow_requests.value,
        hide_collections: account.hide_collections, discoverable: account.discoverable,
        indexable: account.indexable, attribution_domains: account.attribution_domains,
        quote_policy: user.setting_default_quote_policy,
      }
      error = user.nonfunctional_reason
      payload[:state] = { functional: user.functional?, confirmed: user.confirmed?, approved: user.approved?,
                          error_code: error, error: (I18n.t(error, scope: 'accounts.api_errors') unless error.nil?) }
      payload.merge!(associations)
      role = account.user_role
      payload[:role] = role && { id: role.id.to_s, name: role.name, permissions: role.computed_permissions.to_s,
                                color: role.color, highlighted: role.highlighted, collection_limit: role.collection_limit }
      payload
    end
  end

  def render_account(db, id, viewer_id, &enqueue)
    render_loaded_account(db, NativeTimeline::Accounts.new(db, [id], viewer_id), id, &enqueue)
  end

  def render_loaded_account(db, accounts, id)
    account = accounts[id]
    return if !account || account.invalidated_username?

    extras = db.pipeline do |batch|
      results = [accounts.enqueue_emojis(batch, {}), accounts.enqueue_profile_mentions(batch)]
      yield batch if block_given?
      results
    end
    accounts.resolve_extras(*extras)
    accounts.render(id)&.dup
  end
end

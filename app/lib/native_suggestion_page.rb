# frozen_string_literal: true

# The stock service owns source selection, cache fills, shuffling and slicing.
# This reader only projects and formats the selected, nonempty page.
module NativeSuggestionPage
  module_function

  def render(page, viewer_id:)
    return if page.empty? || !render_connection?
    return unless page.all? { |entry| ordinary_entry?(entry) }

    ids = page.map(&:first).uniq
    source = HomeTimelineDatabase
    rows = source.read_status_creation(Account) do |db|
      NativeTimelineAccountQueries::SuggestionProfiles.call(db, ids:, viewer_id:)
    end
    return unless rows && rows.size == ids.size

    accounts = NativeTimeline::Accounts.new(nil, [], viewer_id)
    accounts.load_rows(rows, {})
    return unless ids.all? { |id| ordinary_profile?(accounts[id]) }
    return if Rails.application.config.x.email_subscriptions && Setting['email_subscriptions', source:]

    noindex_default_loaded = false
    noindex_default = nil
    page.map do |id, sources|
      account = accounts[id]
      payload = accounts.render(id)
      if account.user_id && account.preference('noindex', nil).nil?
        unless noindex_default_loaded
          noindex_default = Setting['noindex', source:]
          noindex_default_loaded = true
        end
        payload[:noindex] = noindex_default
      end
      { source: REST::SuggestionSerializer::LEGACY_SOURCE_TYPE_MAP[sources.first], sources:, account: payload }
    end
  rescue JSON::ParserError
    nil # Let stock handle malformed persisted profile settings.
  end

  def render_connection?
    return false if Mastodon::Feature.fasp_enabled?
    return false unless Account.current_shard == :default && NativeApiAuth.account_show_connection?

    pool = Account.connection_pool
    [Account, AccountStat, User, UserRole, Follow, Setting].all? do |model|
      model.connection_pool.equal?(pool) && !model.current_scope && !model.global_current_scope && !model.default_scopes?
    end
  end
  private_class_method :render_connection?

  def ordinary_entry?(entry)
    entry.is_a?(Array) && entry.size == 2 && entry[0].is_a?(Integer) && entry[0].between?(1, (2**63) - 1) &&
      entry[1].is_a?(Array) && entry[1].all?(Symbol)
  end
  private_class_method :ordinary_entry?

  def ordinary_profile?(account)
    # Stock handles incomplete owners, moves, locked follow policy, and
    # EntityCache-backed emoji and mention lookups, including mixed pages.
    return false if account.user_id && !(account.user_approved && account.user_confirmed_at && account.role_id)
    return false if account.moved? || account.unavailable? || account.memorial? || account.silenced? || account.locked?
    return false unless account.username.ascii_only? && NativeTimeline::Urls::SAFE_USERNAME.match?(account.username)
    return false if account.user_settings.present? && !account.user_settings.lstrip.start_with?('{')
    return false if CustomEmoji::SCAN_RE.match?(account.emojifiable_text)

    [account.note, *account.fields.map(&:value)].none? { |text| text.to_s.include?('@') }
  end
  private_class_method :ordinary_profile?
end

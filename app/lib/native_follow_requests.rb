# frozen_string_literal: true

module NativeFollowRequests
  Page = Data.define(:accounts, :request_ids)
  CURSOR_TYPE = ActiveModel::Type::Integer.new(limit: 8)

  module_function

  def load(viewer_id, limit:, max_id:, since_id:)
    binds = { viewer_id:, limit: }
    parts = []
    if max_id.present?
      parts << :before
      binds[:max_id] = CURSOR_TYPE.serialize(max_id)
    end
    if since_id.present?
      parts << :after
      binds[:since_id] = CURSOR_TYPE.serialize(since_id)
    end

    rows = Qsql.with { |db| NativeFollowRequestQueries::Page.variant(*parts).call(db, **binds) }
    Page.new(accounts: rows.map { |row| build_account(row) }, request_ids: rows.map(&:id))
  end

  def render_default(viewer_id, limit:)
    return unless render_connection?

    source = HomeTimelineDatabase
    rows = source.read_status_creation(ApplicationRecord) do |db|
      NativeTimelineAccountQueries::FollowRequests.call(db, viewer_id:, limit:)
    end
    return unless rows
    return Page.new(accounts: [], request_ids: []) if rows.empty?

    accounts = NativeTimeline::Accounts.new(nil, [], viewer_id)
    # Use the stock cached defaults below rather than loading settings as rows.
    accounts.load_rows(rows.index_by(&:id), {})
    return unless rows.all? { |row| ordinary_profile?(accounts[row.id], row.multiple_users) }
    return if Rails.application.config.x.email_subscriptions && Setting['email_subscriptions', source:]

    noindex_default = nil
    default_loaded = false
    payload = rows.map do |row|
      account = accounts[row.id]
      accounts.render(row.id).tap do |json|
        if account.local? && account.user_id && account.preference('noindex', nil).nil?
          unless default_loaded
            noindex_default = Setting['noindex', source:]
            default_loaded = true
          end
          json[:noindex] = noindex_default
        end
      end
    end
    Page.new(accounts: payload, request_ids: rows.map(&:request_id))
  end

  def render_connection?
    return false if DatabaseHelper.replica_enabled?
    return false if [Account, User, AccountStat, Follow, UserRole].any? { |model| model.current_scope || model.global_current_scope || model.default_scopes? }

    if Mastodon::QsqlRuntime.ar_free?
      Mastodon::QsqlRuntime.current_role == :writing && !Qsql.source.transaction_open?
    else
      # Plain profiles never own an Active Record pool. The Rails source's
      # application lease gates the candidate; settings are named reads too.
      NativeApiAuth.account_show_connection? && HomeTimelineDatabase.status_creation_reader_available?(ApplicationRecord)
    end
  end
  private_class_method :render_connection?

  def ordinary_profile?(account, multiple_users)
    # The baseline handles nested moves, ambiguous users, and missing roles.
    # Leave EntityCache-backed emoji and mention lookups there too.
    return false if account.moved? || account.invalidated_username? || multiple_users || (account.user_id && account.role_id.nil?)
    return false if CustomEmoji::SCAN_RE.match?(account.emojifiable_text)
    return true unless account.local?

    NativeTimeline::Urls::SAFE_USERNAME.match?(account.username) && [account.note, *account.fields.map(&:value)].none? { |text| text.to_s.include?('@') }
  end
  private_class_method :ordinary_profile?

  def build_account(row)
    Account.instantiate(row.account_attributes).tap do |account|
      account.association(:account_stat).target = row.stat_attributes && AccountStat.instantiate(row.stat_attributes)
      account.association(:user).target = row.user_attributes && User.instantiate(row.user_attributes)
    end
  end
end

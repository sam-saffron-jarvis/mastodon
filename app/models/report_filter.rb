# frozen_string_literal: true

class ReportFilter
  KEYS = %i(
    resolved
    unresolved
    account_id
    target_account_id
    by_target_domain
    target_origin
  ).freeze

  attr_reader :params

  def initialize(params)
    @params = params.to_h.symbolize_keys
  end

  def results
    scope = status_scope

    relevant_params.each do |key, value|
      scope = scope.merge scope_for(key, value)
    end

    scope
  end

  def review_page(number)
    parts, binds = queue_filters
    limit = Kaminari.config.default_per_page
    offset = ([number.to_i, 1].max - 1) * limit

    records, total, evidence_counts, note_counts = Report.read do |db|
      count = ReportQueries::ReviewQueueCount.variant(*parts).call(db, **binds)
      rows = if offset < count
               ReportQueries::ReviewQueuePage.variant(*parts, :newest_first, :offset).call(db, **binds, limit:, offset:)
             else
               []
             end
      reports = load_reports_with_accounts(db, rows)
      evidence = ReportQueries::QueueEvidenceCounts.call(db, ids: reports.map(&:id))
      notes = AccountModerationNoteQueries::CountsForTargets.call(db, target_account_ids: reports.map(&:target_account_id).uniq)
      [reports, count, evidence, notes]
    end

    [Kaminari.paginate_array(records, total_count: total, limit:, offset:), evidence_counts, note_counts]
  end

  def api_page(limit:, max_id: nil, since_id: nil, min_id: nil)
    parts, binds = queue_filters
    oldest_first = min_id.present?
    lower_bound = oldest_first ? min_id : since_id
    if lower_bound.present?
      parts << :after
      binds[:after_id] = lower_bound.to_i
    end
    if max_id.present?
      parts << :before
      binds[:before_id] = max_id.to_i
    end
    parts << (oldest_first ? :oldest_first : :newest_first)

    reports = Report.read do |db|
      rows = ReportQueries::ReviewQueuePage.variant(*parts).call(db, **binds, limit:)
      load_reports_with_accounts(db, rows)
    end
    oldest_first ? reports.reverse : reports
  end

  private

  def queue_filters
    parts = []
    binds = {}
    resolution = resolution_filter
    parts << resolution if resolution

    relevant_params.each do |key, value|
      case key.to_sym
      when :account_id
        parts << :reporter
        binds[:reporter_id] = value.to_i
      when :target_account_id
        parts << :target
        binds[:target_id] = value.to_i
      when :by_target_domain
        if value.nil?
          parts << :local_target
        else
          parts << :target_domain
          binds[:domain] = value
        end
      when :target_origin
        case value.to_s
        when 'local' then parts << :local_target
        when 'remote' then parts << :remote_target
        else raise Mastodon::InvalidParameterError, "Unknown value: #{value}"
        end
      else
        raise Mastodon::InvalidParameterError, "Unknown filter: #{key}"
      end
    end

    [parts.uniq, binds]
  end

  def load_reports_with_accounts(db, rows)
    reports = rows.map { |row| Report.from_row(row) }
    ids = reports.flat_map { |report| [report.account_id, report.target_account_id, report.assigned_account_id, report.action_taken_by_account_id] }.compact.uniq
    return reports if ids.empty?

    accounts = AccountQueries::WithUserAndStatForIds.call(db, ids:).to_h do |row|
      account = Account.instantiate(row.account_attributes)
      user = User.instantiate(row.user_attributes)
      user&.preload_account(account)
      account.preload_user(user)
      account.preload_account_stat(AccountStat.instantiate(row.stat_attributes))
      [account.id, account]
    end
    reports.each { |report| report.preload_review_accounts(accounts) }
  end

  def resolution_filter
    resolved = ActiveModel::Type::Boolean.new.cast(params[:resolved])
    unresolved = ActiveModel::Type::Boolean.new.cast(params[:unresolved])

    return if resolved && unresolved

    resolved ? :closed : :open
  end

  def relevant_params
    params.except(:resolved, :unresolved).tap do |args|
      args.delete(:target_origin) if origin_is_remote_and_domain_present?
    end
  end

  def origin_is_remote_and_domain_present?
    params[:target_origin] == 'remote' && params[:by_target_domain].present?
  end

  def status_scope
    case resolution_filter
    when :open then Report.unresolved
    when :closed then Report.resolved
    else Report.all
    end
  end

  def scope_for(key, value)
    case key.to_sym
    when :by_target_domain
      Report.where(target_account: Account.where(domain: value))
    when :account_id
      Report.where(account_id: value)
    when :target_account_id
      Report.where(target_account_id: value)
    when :target_origin
      target_origin_scope(value)
    else
      raise Mastodon::InvalidParameterError, "Unknown filter: #{key}"
    end
  end

  def target_origin_scope(value)
    case value.to_sym
    when :local
      Report.where(target_account: Account.local)
    when :remote
      Report.where(target_account: Account.remote)
    else
      raise Mastodon::InvalidParameterError, "Unknown value: #{value}"
    end
  end
end

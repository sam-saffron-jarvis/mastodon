# frozen_string_literal: true

class NativeAccountStatuses
  Queries = NativeAccountStatusQueries

  attr_reader :statuses

  def initialize(account_id, viewer, limit:, params:)
    @account_id = account_id
    @viewer_id = viewer&.id
    @viewer_domain = viewer&.domain
    @limit = limit
    @params = params
  end

  def load
    Qsql.with do |db|
      ids = select_page(db, Queries::Page)
      next :missing unless ids

      @statuses = []
      next :loaded if ids.empty?

      rows = NativeTimelineQueries::Related.call(db, ids:).index_by(&:id)
      next :unsupported unless rows.size == ids.size

      @page = NativeTimeline::StatusPage.new(@viewer_id)
      next :unsupported unless @page.load(db, ids.map { |id| rows.fetch(id) })

      @statuses = @page.statuses
      :loaded
    end
  end

  # A missing account is distinct from an existing account with an empty page.
  def select_rows(db)
    select_page(db, Queries::PageRows)
  end

  def json
    ActiveSupport::JSON.encode(statuses.map { |status| @page.render(status) }, escape: false)
  end

  private

  def select_page(db, query)
    access = Queries::AccountAccess.call(db, account_id: @account_id, viewer_id: @viewer_id, viewer_domain: @viewer_domain)
    return unless access
    return [] if access.unavailable || (another_account? && access.blocked)

    page_rows(db, access, query)
  end

  def another_account?
    @viewer_id && @viewer_id != @account_id
  end

  def page_rows(db, access, query)
    upward = @params[:min_id].present?
    visibilities, mention_visibilities = visible_levels(access)
    only_media = truthy?(:only_media)
    exclude_replies = truthy?(:exclude_replies)
    exclude_reblogs = truthy?(:exclude_reblogs)
    tagged = @params[:tagged].present?
    parts = [page_order(upward, only_media || exclude_replies || exclude_reblogs || tagged)]
    binds = {
      account_id: @account_id,
      viewer_id: @viewer_id,
      limit: @limit,
      visibilities: visibilities,
      mention_visibilities: mention_visibilities,
      exclude_replies: exclude_replies,
      exclude_reblogs: exclude_reblogs,
      only_media: only_media,
      tag: (HashtagNormalizer.new.normalize(@params[:tagged]) if tagged),
    }
    add_cursors(parts, binds, upward)
    if another_account? && !only_media && !exclude_reblogs && !tagged
      parts << :boosts
      binds[:excluded_accounts] = Rails.cache.fetch("exclude_account_ids_for:#{@viewer_id}") { Queries::ExcludedAccounts.call(db, viewer_id: @viewer_id) }
      binds[:excluded_domains] = Rails.cache.fetch("exclude_domains_for:#{@viewer_id}") { Queries::ExcludedDomains.call(db, viewer_id: @viewer_id) }
    end
    rows = query.variant(*parts).call(db, **binds)
    upward ? rows.reverse : rows
  end

  def page_order(upward, status_filter)
    return upward ? :up : :down unless truthy?(:pinned)
    return :pinned_up if upward

    # Stock merges the active Status filter after the pin scope, replacing its order.
    status_filter ? :pinned_filtered : :pinned
  end

  def visible_levels(access)
    return [[0, 1], []] unless @viewer_id

    if truthy?(:exclude_direct)
      return [[0, 1, 2], []] if !another_account? || access.following

      return [[0, 1], [2]]
    end

    return [[0, 1, 2, 3, 4], []] unless another_account?

    [access.following ? [0, 1, 2] : [0, 1], [2, 3, 4]]
  end

  def add_cursors(parts, binds, upward)
    if @params[:max_id].present?
      parts << :before
      binds[:before_id] = @params[:max_id].to_i
    end
    lower = upward ? @params[:min_id] : @params[:since_id]
    if lower.present?
      parts << :after
      binds[:after_id] = lower.to_i
    end
  end

  def truthy?(key)
    !!ActiveModel::Type::Boolean.new.cast(@params[key])
  end
end

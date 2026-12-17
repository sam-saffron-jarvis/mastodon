# frozen_string_literal: true

# Home, bookmarks and the grouped inbox project typed rows directly. Endpoints that
# already own Status records and policy-bearing quote targets use preload.
module HomeStatusPage
  SIGNED_BIGINT = (-(1 << 63)...(1 << 63)).freeze
  EMPTY = [].freeze
  private_constant :SIGNED_BIGINT, :EMPTY

  Selection = Data.define(:ids, :account_id, :limit, :filters, :oldest_window, :read_required) do
    def read_required? = read_required

    def load(db)
      return [] unless read_required?

      query = oldest_window ? HomeStatusPageQueries::OldestWindow : HomeStatusPageQueries::Newest
      query.call(db, ids:, account_id:, limit:, **filters)
    end
  end

  # The graph for a timeline is bounded: each row can render one
  # original post. Replies need only their IDs, not the parent or its author.
  def self.project(rows, render_media: false)
    return [] if rows.empty?

    render_media &&= !DatabaseHelper.replica_enabled?
    HomeTimelineDatabase.with(connection_owner: ApplicationRecord) do |db|
      boosts = HomeStatusPageQueries::Related.call(db, ids: rows.filter_map(&:reblog_of_id).uniq)
      # Legacy chains can require deeper associations. Leave just these
      # pages to the existing Status graph loader, not a partial projection.
      if boosts.each_value.any?(&:reblog_of_id)
        next preload(rows.map { |row| Status.instantiate(row.to_h.stringify_keys) }, render_media:)
      end

      selected = (rows + boosts.values).uniq(&:id)
      payloads = load_payloads(db, selected, render_media:)
      author_ids = author_ids(selected, payloads, render_media:)
      quote_ids = quote_target_ids(rows, boosts, payloads)
      author_rows, related_rows = db.pipeline do |batch|
        [batch.call(NativeTimelineAccountQueries::PageAuthors, ids: author_ids),
         batch.call(HomeStatusPageQueries::Related, ids: quote_ids)]
      end
      authors = author_rows.value.transform_values! { |row| TimelineAuthor.new(row) }
      quote_targets = related_rows.value.transform_values! { |row| Status.instantiate(row.to_h.stringify_keys) }
      originals = boosts.transform_values do |row|
        TimelinePost.new(row, payloads.fetch(row.id), authors, render_media:)
      end
      posts = rows.map do |row|
        TimelinePost.new(row, payloads.fetch(row.id), authors, render_media:, reblog: originals[row.reblog_of_id])
      end
      posts.each do |post|
        quote = post.proper&.quote
        quote&.preload_quoted_status(quote_targets[quote.quoted_status_id])
      end
      posts
    end
  end

  def self.quote_target_ids(rows, boosts, payloads)
    rows.filter_map do |row|
      proper = row.reblog_of_id ? boosts[row.reblog_of_id] : row
      quote = proper && payloads.fetch(proper.id).quote
      quote && Quote.instantiate(quote).quoted_status_id
    end.compact.uniq
  end
  private_class_method :quote_target_ids

  def self.author_ids(selected, payloads, render_media:)
    ids = selected.map(&:account_id)
    payloads.each_value do |payload|
      payload.mentions&.each { |mention| ids << mention.fetch('account_id') }
      ids << payload.card['author_account_id'] if payload.card
      payload.attachments&.each { |item| ids << item['account_id'] } if render_media
    end
    ids.compact.uniq
  end
  private_class_method :author_ids

  def self.load_payloads(db, selected, render_media:)
    HomeStatusPageQueries::Payloads.call(db, ids: selected.map(&:id), poll_ids: selected.map(&:poll_id),
                                           conversation_ids: selected.map(&:conversation_id), application_ids: selected.map(&:application_id), render_media:)
  end
  private_class_method :load_payloads

  def self.preload(statuses, render_media: false)
    return statuses if statuses.empty?

    attach_related_statuses(statuses)
    related = statuses.filter_map(&:thread).compact
    preload_payloads(statuses + statuses.filter_map(&:reblog), related, render_media: render_media && !DatabaseHelper.replica_enabled?)
    statuses
  end

  # Quote author/relationship accounts for the ordinary serializer path.
  def self.preload_render_quote_accounts(statuses, render_media: false)
    quotes, targets, ids = quote_account_scope(statuses)
    if render_media && DatabaseHelper.replica_enabled?
      refresh_media_targets(statuses, quotes, targets, ids)
      return
    end
    return if ids.empty?

    authors = HomeTimelineDatabase.with(connection_owner: ApplicationRecord) { |db| load_authors(db, ids) }
    attach_quote_accounts(quotes, targets, authors)
  end

  def self.quote_account_scope(statuses)
    quotes = statuses.filter_map { |status| status.proper&.quote }
    local_or_accepted = quotes.select { |quote| quote.accepted? || quote.status&.local? }
    targets = local_or_accepted.filter_map(&:quoted_status)
    ids = (quotes.filter_map(&:quoted_account_id) + targets.map(&:account_id)).uniq
    [quotes, targets, ids]
  end

  def self.attach_quote_accounts(quotes, targets, authors)
    targets.each { |status| status.preload_account(authors[status.account_id]) }
    quotes.each { |quote| quote.preload_quoted_account(authors[quote.quoted_account_id]) }
  end

  # The page may have come from a replica. Decide which bodies need a
  # payload on the rendering role, with the same policy as the serializer.
  # This is a preload, not an authorization result: the serializer still
  # checks visibility, including the shallow quote inside each target.
  def self.preload_render_quotes(statuses, viewer, render_media:)
    targets = statuses.filter_map do |status|
      quote = status.proper&.quote
      Quotes::Render.new(quote, viewer).quoted_status if quote&.accepted?
    end
    preload_payloads(targets, [], nested_quotes: true, render_media:) unless targets.empty?
  end

  # Show has already authorized this row. Keep its recoverable read boundary
  # and reject unsupported graphs before loading the author or any media.
  def self.project_singleton(row)
    HomeTimelineDatabase.read_status_creation do |db|
      payloads = load_payloads(db, [row], render_media: true)
      payload = payloads.fetch(row.id)
      next unless yield payload

      authors = TimelineAuthor.load(db, author_ids([row], payloads, render_media: true))
      TimelinePost.new(row, payload, authors, render_media: true)
    end
  end

  def self.preload_payloads(occurrences, related, render_media:, nested_quotes: false)
    selected = occurrences.uniq(&:id)
    return false if selected.empty?

    media = []
    HomeTimelineDatabase.with(connection_owner: ApplicationRecord) do |db|
      payloads = load_payloads(db, selected, render_media:)
      selected.each do |status|
        row = payloads.fetch(status.id)
        attachments = attach_payload(status, row)
        attachments.each { |attachment| media << [attachment, status, row.media_status_kept] } if render_media
      end

      quote_targets = {}
      if nested_quotes
        quotes = selected.filter_map(&:quote)
        quote_targets = fetch_related(db, quotes.filter_map(&:quoted_status_id).uniq)
        quotes.each { |quote| quote.preload_quoted_status(quote_targets[quote.quoted_status_id]) }
      end

      cards = selected.filter_map { |status| status.preview_cards_status&.preview_card }
      author_targets = selected + related + selected.flat_map(&:active_mentions)
      author_targets.concat(quote_targets.values) if nested_quotes
      author_ids = author_targets.map(&:account_id) + cards.map(&:author_account_id)
      author_ids.concat(media.filter_map { |attachment,| attachment.account_id unless attachment.account_loaded? }) if render_media
      author_ids = author_ids.compact.uniq
      if render_media
        other_ids = media.filter_map { |attachment, status, _| attachment.status_id unless attachment.status_id == status.id }.uniq
        author_rows, related_rows = db.pipeline do |batch|
          [batch.call(HomeStatusPageQueries::Authors, ids: author_ids),
           batch.call(HomeStatusPageQueries::Related, ids: other_ids)]
        end
        authors = build_authors(author_rows.value)
        other = related_rows.value.transform_values! { |row| Status.instantiate(row.to_h.stringify_keys) }
        author_targets.each { |record| record.preload_account(authors[record.account_id]) }
        cards.each { |card| card.preload_author_account(authors[card.author_account_id]) }
        attach_media_targets(media, authors, other)
      else
        authors = load_authors(db, author_ids)
        author_targets.each { |record| record.preload_account(authors[record.account_id]) }
        cards.each { |card| card.preload_author_account(authors[card.author_account_id]) }
      end
      true
    end
  end
  private_class_method :preload_payloads

  # Media may come from an earlier snapshot (e.g. quote filters). Resolve
  # every other owner status together, never one query per attachment.
  def self.attach_media_targets(media, authors, other)
    media.each do |attachment, status, kept|
      attachment.preload_account(authors[attachment.account_id]) unless attachment.account_loaded?
      next if attachment.status_id.nil?

      target = if attachment.status_id == status.id
                 status if kept && status.persisted?
               else
                 other[attachment.status_id]
               end
      attachment.preload_status(target)
    end
  end
  private_class_method :attach_media_targets

  # Never use replica state to decide whether a media URL is still public.
  def self.refresh_media_targets(statuses, quotes, targets, quote_ids)
    media = (statuses + statuses.filter_map(&:reblog)).flat_map(&:media_attachments)
    if media.empty?
      return if quote_ids.empty?

      authors = HomeTimelineDatabase.with(connection_owner: ApplicationRecord) { |db| load_authors(db, quote_ids) }
      attach_quote_accounts(quotes, targets, authors)
      return
    end

    media_account_ids = media.filter_map(&:account_id).uniq
    media_status_ids = media.filter_map(&:status_id).uniq
    HomeTimelineDatabase.with(connection_owner: ApplicationRecord) do |db|
      owner_rows, kept_rows, quote_rows = db.pipeline do |batch|
        [batch.call(HomeStatusPageQueries::Authors, ids: media_account_ids),
         batch.call(HomeStatusPageQueries::Related, ids: media_status_ids),
         batch.call(HomeStatusPageQueries::Authors, ids: quote_ids)]
      end
      owners = build_authors(owner_rows.value)
      kept = kept_rows.value.transform_values! { |row| Status.instantiate(row.to_h.stringify_keys) }
      media.each do |attachment|
        attachment.preload_account(owners[attachment.account_id])
        attachment.preload_status(kept[attachment.status_id])
      end
      attach_quote_accounts(quotes, targets, build_authors(quote_rows.value)) unless quote_ids.empty?
    end
  end
  private_class_method :refresh_media_targets

  # The reader only needs these fields if keyword filters read searchable text.
  def self.preload_filter_inputs(statuses)
    targets = statuses.reject { |status| status.is_a?(TimelinePost) || status.reblog? || (status.media_attachments_loaded? && status.poll_loaded?) }
    return if targets.empty?

    rows = HomeTimelineDatabase.with(connection_owner: ApplicationRecord) do |db|
      HomeStatusPageQueries::QuoteFilterPayloads.call(db, ids: targets.map(&:id), poll_ids: targets.map(&:poll_id))
    end
    targets.each do |status|
      row = rows.fetch(status.id)
      status.preload_poll(row.poll && Poll.instantiate(row.poll)) unless status.poll_loaded?
      status.preload_media_attachments(row.attachments ? row.attachments.map { |data| MediaAttachment.instantiate(data) } : []) unless status.media_attachments_loaded?
    end
  end

  def self.preload_quote_targets(statuses)
    quotes = statuses.filter_map { |status| status.proper&.quote }
    pending = quotes.reject { |quote| quote.instance_variable_defined?(:@quoted_status) }
    return statuses if pending.empty?

    ids = pending.filter_map(&:quoted_status_id).uniq
    related = load_related(ids)
    pending.each { |quote| quote.preload_quoted_status(related[quote.quoted_status_id]) }
    statuses
  end

  def self.attach_related_statuses(statuses)
    ids = statuses.flat_map { |status| [status.in_reply_to_id, status.reblog_of_id] }.compact.uniq
    related = load_related(ids)
    statuses.each do |status|
      status.preload_thread(related[status.in_reply_to_id])
      status.preload_reblog(related[status.reblog_of_id])
    end
  end
  private_class_method :attach_related_statuses

  def self.load_related(ids)
    return {} if ids.empty?

    HomeTimelineDatabase.with(connection_owner: ApplicationRecord) { |db| fetch_related(db, ids) }
  end

  def self.fetch_related(db, ids)
    return {} if ids.empty?

    rows = HomeStatusPageQueries::Related.call(db, ids:)
    rows.transform_values! { |row| Status.instantiate(row.to_h.stringify_keys) }
  end
  private_class_method :fetch_related

  def self.load_authors(db, ids)
    return {} if ids.empty?

    build_authors(HomeStatusPageQueries::Authors.call(db, ids:))
  end

  def self.build_authors(rows)
    rows.transform_values! { |row| build_author(row) }
  end

  def self.build_author(row)
    account = Account.instantiate(row.attributes)
    account.preload_account_stat(row.stats && AccountStat.instantiate(row.stats))
    user = row.owner && User.instantiate(row.owner)
    account.preload_user(user)
    if user
      user.preload_account(account)
      user.preload_role(row.role && UserRole.instantiate(row.role))
    end
    account
  end
  private_class_method :build_author

  def self.attach_payload(status, row)
    quote = row.quote && Quote.instantiate(row.quote)
    quote.preload_status(status) if quote
    status.preload_quote(quote)
    mentions = row.mentions ? row.mentions.map do |data|
      mention = Mention.instantiate(data)
      mention.preload_status(status)
      mention
    end : []
    # The page query returns only active mentions. Permission checks can
    # still need silent access grants, so leave the full association unread.
    status.preload_active_mentions(mentions)
    stat = StatusStat.instantiate(
      'status_id' => status.id,
      'replies_count' => row.replies_count,
      'reblogs_count' => row.reblogs_count,
      'favourites_count' => row.favourites_count,
      'quotes_count' => row.quotes_count,
      'untrusted_reblogs_count' => row.untrusted_reblogs_count,
      'untrusted_favourites_count' => row.untrusted_favourites_count
    )
    stat.preload_status(status)
    status.preload_status_stat(stat)
    status.preload_application(row.application && Doorkeeper::Application.instantiate(row.application))
    status.preload_conversation(row.conversation && Conversation.instantiate(row.conversation))
    status.preload_poll(row.poll && Poll.instantiate(row.poll)) unless status.poll_loaded?
    unless status.media_attachments_loaded?
      status.preload_media_attachments(Array(row.attachments).map { |data| MediaAttachment.instantiate(data) })
    end
    status.preload_tags(row.tags ? row.tags.map { |data| Tag.instantiate(data) } : [])
    status.preload_tagged_objects(row.tagged_objects ? row.tagged_objects.map { |data| build_tagged_object(status, data) } : [])
    status.preload_preview_cards_status(PreviewCardsStatus.from_payload(row.card_link, row.card))
    status.media_attachments
  end
  private_class_method :attach_payload

  def self.build_tagged_object(status, data)
    data = data.transform_keys(&:to_s)
    tagged = TaggedObject.from_row(data.except('collection'))
    tagged.preload_status(status)
    if tagged.object_type == 'Collection'
      attributes = data['collection']
      tagged.preload_object(attributes && Collection.instantiate(attributes))
    end
    tagged
  end

  def self.select_candidates(redis:, account_id:, limit:, max_id:, since_id:, min_id:, filters:, feed_type: :home)
    max_id = max_id.presence&.to_i
    since_id = since_id.presence&.to_i
    min_id = min_id.presence&.to_i
    flags = {
      exclude_direct: !!filters[:exclude_direct],
      exclude_reblogs: !!filters[:exclude_reblogs],
      exclude_quotes: !!filters[:exclude_quotes],
      exclude_replies: !!filters[:exclude_replies],
    }
    filtered = flags.value?(true)
    redis_limit = [0, limit] unless filtered
    key = FeedManager.instance.key(feed_type, account_id)
    high = "(#{max_id || '+inf'}"
    members = if min_id.nil?
                redis.zrevrangebyscore(key, high, "(#{since_id || '-inf'}", limit: redis_limit, with_scores: true)
              else
                redis.zrangebyscore(key, "(#{min_id}", high, limit: redis_limit, with_scores: true)
              end

    ids = members.filter_map do |member, _score|
      id = member.to_i
      id if SIGNED_BIGINT.cover?(id)
    end
    oldest_window = !min_id.nil? && filtered
    read_required = oldest_window || members.length > 1 || !ids.empty?
    Selection.new(ids:, account_id:, limit:, filters: flags, oldest_window:, read_required:)
  end
end

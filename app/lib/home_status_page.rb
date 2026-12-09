# frozen_string_literal: true

# The ordinary HomeFeed's bounded Redis window and qsql status page reads.
module HomeStatusPage
  SIGNED_BIGINT = (-(1 << 63)...(1 << 63)).freeze
  private_constant :SIGNED_BIGINT

  Selection = Data.define(:ids, :account_id, :limit, :filters, :oldest_window, :read_required) do
    def read_required? = read_required

    def load(db)
      return [] unless read_required?

      query = oldest_window ? HomeStatusPageQueries::OldestWindow : HomeStatusPageQueries::Newest
      query.call(db, ids:, account_id:, limit:, **filters)
    end
  end

  def self.preload(statuses)
    return statuses if statuses.empty?

    attach_related_statuses(statuses)
    preload_payloads(statuses + statuses.filter_map(&:reblog), statuses.filter_map(&:thread))
    statuses
  end

  # The stock serializer gets these accounts on the rendering connection:
  # quoted_account supplies relationship keys; the status's account is used
  # for policy and URLs. These need not be the same account.
  def self.preload_render_quote_accounts(statuses)
    quotes = statuses.filter_map { |status| status.proper&.quote }
    return if quotes.empty?

    local_or_accepted = quotes.select { |quote| quote.accepted? || quote.status.local? }
    targets = local_or_accepted.filter_map(&:quoted_status)
    ids = (quotes.filter_map(&:quoted_account_id) + targets.map(&:account_id)).uniq
    return if ids.empty?

    authors = HomeTimelineDatabase.with { |db| load_authors(db, ids) }
    targets.each { |status| status.association(:account).target = authors[status.account_id] }
    quotes.each { |quote| quote.association(:quoted_account).target = authors[quote.quoted_account_id] }
  end

  def self.preload_render_quote_status(status)
    preload_payloads([status], [], nested_quotes: true) unless status.association(:status_stat).loaded?
  end

  def self.preload_payloads(occurrences, related, nested_quotes: false)
    selected = occurrences.uniq(&:id)
    HomeTimelineDatabase.with do |db|
      payloads = HomeStatusPageQueries::Payloads.call(db, ids: selected.map(&:id), poll_ids: selected.map(&:poll_id),
                                                         conversation_ids: selected.map(&:conversation_id), application_ids: selected.map(&:application_id))
      occurrences.each { |status| attach_payload(status, payloads.fetch(status.id)) }
      cards = occurrences.filter_map { |status| status.preview_cards_status&.preview_card }
      author_targets = occurrences + related + occurrences.flat_map(&:active_mentions)
      if nested_quotes
        quotes = occurrences.filter_map(&:quote)
        quote_targets = fetch_related(db, quotes.filter_map(&:quoted_status_id).uniq)
        quotes.each { |quote| quote.association(:quoted_status).target = quote_targets[quote.quoted_status_id] }
        author_targets.concat(quote_targets.values).reject! { |record| record.association(:account).loaded? }
      end
      author_ids = (author_targets.map(&:account_id) + cards.map(&:author_account_id)).compact.uniq
      authors = load_authors(db, author_ids)
      author_targets.each { |record| record.association(:account).target = authors[record.account_id] }
      cards.each { |card| card.association(:author_account).target = authors[card.author_account_id] }
    end
    # Other polymorphic targets still use their model's association scope.
    tagged_objects = occurrences.flat_map(&:tagged_objects).reject { |tagged| tagged.association(:object).loaded? }
    ActiveRecord::Associations::Preloader.new(records: tagged_objects, associations: :object).call unless tagged_objects.empty?
  end
  private_class_method :preload_payloads

  # The reader only needs these fields if keyword filters read searchable
  # text. Other quote payloads remain owned by the rendering connection.
  def self.preload_filter_inputs(statuses)
    targets = statuses.reject { |status| status.reblog? || (status.association(:media_attachments).loaded? && status.association(:preloadable_poll).loaded?) }
    return if targets.empty?

    rows = HomeTimelineDatabase.with do |db|
      HomeStatusPageQueries::QuoteFilterPayloads.call(db, ids: targets.map(&:id), poll_ids: targets.map(&:poll_id))
    end
    targets.each do |status|
      row = rows.fetch(status.id)
      poll = status.association(:preloadable_poll)
      poll.target = row.poll && Poll.instantiate(row.poll) unless poll.loaded?
      media = status.association(:media_attachments)
      media.target = row.attachments ? row.attachments.map { |data| MediaAttachment.instantiate(data) } : [] unless media.loaded?
    end
  end

  def self.preload_quote_targets(statuses)
    quotes = statuses.filter_map { |status| status.proper&.quote }
    ids = quotes.filter_map(&:quoted_status_id).uniq
    related = load_related(ids)
    quotes.each { |quote| quote.association(:quoted_status).target = related[quote.quoted_status_id] }
    statuses
  end

  def self.attach_related_statuses(statuses)
    ids = statuses.flat_map { |status| [status.in_reply_to_id, status.reblog_of_id] }.compact.uniq
    related = load_related(ids)
    statuses.each do |status|
      status.association(:thread).target = related[status.in_reply_to_id]
      status.association(:reblog).target = related[status.reblog_of_id]
    end
  end
  private_class_method :attach_related_statuses

  def self.load_related(ids)
    return {} if ids.empty?

    HomeTimelineDatabase.with { |db| fetch_related(db, ids) }
  end
  private_class_method :load_related

  def self.fetch_related(db, ids)
    HomeStatusPageQueries::Related.call(db, ids:).transform_values! { |row| Status.instantiate(row.to_h.stringify_keys) }
  end
  private_class_method :fetch_related

  def self.load_authors(db, ids)
    HomeStatusPageQueries::Authors.call(db, ids:).transform_values! { |row| build_author(row) }
  end
  private_class_method :load_authors

  def self.build_author(row)
    account = Account.instantiate(row.attributes)
    account.association(:account_stat).target = row.stats && AccountStat.instantiate(row.stats)
    user = row.owner && User.instantiate(row.owner)
    account.association(:user).target = user
    if user
      user.association(:account).target = account
      user.association(:role).target = row.role && UserRole.instantiate(row.role)
    end
    account
  end
  private_class_method :build_author

  def self.attach_payload(status, row)
    quote = row.quote && Quote.instantiate(row.quote)
    quote.association(:status).target = status if quote
    status.association(:quote).target = quote
    status.association(:active_mentions).target = row.mentions ? row.mentions.map { |data| Mention.instantiate(data) } : []
    status.association(:status_stat).target = row
    status.association(:application).target = row.application && Doorkeeper::Application.instantiate(row.application)
    status.association(:conversation).target = row.conversation && Conversation.instantiate(row.conversation)
    poll = status.association(:preloadable_poll)
    poll.target = row.poll && Poll.instantiate(row.poll) unless poll.loaded?
    media = status.association(:media_attachments)
    media.target = row.attachments ? row.attachments.map { |data| MediaAttachment.instantiate(data) } : [] unless media.loaded?
    status.association(:tags).target = row.tags ? row.tags.map { |data| Tag.instantiate(data) } : []
    status.association(:tagged_objects).target = row.tagged_objects ? row.tagged_objects.map { |data| build_tagged_object(status, data) } : []
    card_link = row.card_link && PreviewCardsStatus.instantiate(row.card_link)
    card_link.association(:preview_card).target = row.card && PreviewCard.instantiate(row.card) if card_link
    status.association(:preview_cards_status).target = card_link
  end
  private_class_method :attach_payload

  def self.build_tagged_object(status, data)
    tagged = TaggedObject.instantiate(data.except('collection'))
    tagged.association(:status).target = status
    if tagged.object_type == 'Collection'
      attributes = data['collection']
      tagged.association(:object).target = attributes && Collection.instantiate(attributes)
    end
    tagged
  end
  private_class_method :build_tagged_object

  def self.select_candidates(redis:, account_id:, limit:, max_id:, since_id:, min_id:, filters:)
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
    key = FeedManager.instance.key(:home, account_id)
    high = "(#{max_id || '+inf'}"
    members = if min_id.nil?
                redis.zrevrangebyscore(key, high, "(#{since_id || '-inf'}", limit: redis_limit, with_scores: true)
              else
                redis.zrangebyscore(key, "(#{min_id}", high, limit: redis_limit, with_scores: true)
              end

    # The member (not its score) is the ID. A duplicate/coercion miss consumes
    # any Redis window slot it occupied, so only drop overflow after selection.
    ids = members.filter_map do |member, _score|
      id = member.to_i
      id if SIGNED_BIGINT.cover?(id)
    end
    oldest_window = !min_id.nil? && filtered
    # Stock skips an empty reverse predicate (including Redis LIMIT 0) and
    # a lone unbindable ID. A multi-member IN is still a real kept-row read
    # after ID normalization, even if no bigint survives. The filtered forward
    # path always executes its outer SELECT. A SQL LIMIT 0 suppresses rows,
    # not the bounded read or an error on the selected connection.
    read_required = oldest_window || members.length > 1 || !ids.empty?
    Selection.new(ids:, account_id:, limit:, filters: flags, oldest_window:, read_required:)
  end
end

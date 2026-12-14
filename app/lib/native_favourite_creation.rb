# frozen_string_literal: true

# The standalone bookmark prototype's narrow status/author loader and AMS
# preloads, adapted to favourite policy and the post-commit render boundary.
class NativeFavouriteCreation
  Queries = FavouriteQueries
  private_constant :Queries

  attr_reader :status

  # Keep StatusPolicy in charge of when it asks for the author and block.
  # The requested row can be older than the associated account snapshot.
  class ShowPolicy < StatusPolicy
    private

    def author
      association = record.association(:account)
      unless association.loaded? || association.target
        account = NativeFavouriteCreation.load_author(record.account_id)
        NativeApiAuth.preload(record, :account, account) if account
      end
      super
    end

    def author_blocking?
      if author.local? && current_account.local? && !current_account.instance_variable_get(:@preloaded_relations)
        blocked = NativeFavouriteCreation.show_blocked?(author.id, current_account.id)
        return blocked unless blocked.nil?
      end

      super
    end
  end

  def self.load(id, viewer)
    return unless viewer.instance_of?(Account) && viewer.local? && supported_models?

    # An unavailable read must still fall back to Rails. A successful miss
    # already observed the kept status at the stock lookup boundary.
    result = HomeTimelineDatabase.read_status_creation(Status) { |db| [Queries::WriteRoot.call(db, id: id.to_i)] }
    return unless result

    row = result.first
    row ? new(row, viewer) : :missing
  end

  def self.load_viewerless(id)
    return unless kept_status_scope?
    return unless show_author_connection?

    HomeTimelineDatabase.read_status_creation(Status) do |db|
      row = Queries::ViewerlessShow.call(db, id: id.to_i)
      row ? Status.instantiate(row.to_h.stringify_keys) : :missing
    end
  end

  def self.load_author(id)
    return unless show_author_connection?

    row = HomeTimelineDatabase.read_status_creation(Account) { |db| Queries::ShowAuthor.call(db, id:) }
    NativeApiAuth.instantiate(Account, row.attributes) if row
  end

  def self.show_blocked?(author_id, viewer_id)
    return unless supported_models?

    HomeTimelineDatabase.read_status_creation(Block) { |db| Queries::ShowBlocked.call(db, author_id:, viewer_id:) }
  end

  def self.show_author_connection?
    return false unless !Status.respond_to?(:plain_record?) && Status.respond_to?(:connection_pool)
    Account.connection_pool.equal?(Status.connection_pool) && !Account.current_scope && !Account.global_current_scope &&
      !Account.default_scopes? && !Status.reflect_on_association(:account).has_scope?
  end
  private_class_method :show_author_connection?

  def self.kept_status_scope?
    return false unless !Status.respond_to?(:plain_record?) && Status.respond_to?(:connection_pool)
    # The stock default scope only orders and excludes discarded statuses.
    !Status.current_scope && !Status.global_current_scope && Status.default_scopes.one? && Status.discard_column == :deleted_at
  end
  private_class_method :kept_status_scope?

  def self.supported_models?
    return false unless !Status.respond_to?(:plain_record?) && defined?(ApplicationRecord) && ApplicationRecord.respond_to?(:connection_pool) && Status.respond_to?(:connection_pool)
    pool = ApplicationRecord.connection_pool
    return false unless Status.connection_pool.equal?(pool) && kept_status_scope?

    [Account, AccountStat, Block, Conversation, Doorkeeper::Application, Follow, MediaAttachment, Mention, Poll,
     PreviewCard, PreviewCardsStatus, Quote, Setting, StatusPin, StatusStat, Tag, TaggedObject, User, UserRole].all? do |model|
      next false unless model.respond_to?(:connection_pool)

      model.connection_pool.equal?(pool) && !model.current_scope && !model.global_current_scope && !model.default_scopes?
    end
  end

  def initialize(row, viewer)
    @viewer = viewer
    attributes = row.to_h.stringify_keys
    @supported_root = attributes.delete('standalone_eligible')
    @status = NativeApiAuth.instantiate(Status, attributes)
  end

  def supported_root?
    @supported_root
  end

  def available?
    NativeApiAuth.favourite_creation_connection? && self.class.supported_models?
  end

  def supported_render?
    @author = @status.account
    return false unless @author.local? && @author.id != -99 && !@author.moved?

    fields = @author.fields
    profile_text = [@author.note, @author.display_name, fields.map(&:name), fields.map(&:value)].join(' ')
    !CustomEmoji::SCAN_RE.match?(@status.text.to_s) && !CustomEmoji::SCAN_RE.match?(profile_text) &&
      [@author.note, *fields.map(&:value)].none? { |text| text.present? && TextFormatter.new(text).entities.any? { |entity| entity[:screen_name] } }
  end

  def with_favourite_policy
    return yield unless available?

    row = HomeTimelineDatabase.with { |db| Queries::WritePolicy.call(db, author_id: @author.id, viewer_id: @viewer.id) }
    with_policy(blocked_by: { @author.id => row.blocked_by_author }, blocking: { @author.id => row.blocking_author }) { yield }
  end

  # Read on demand, where stock checks quote eligibility, after commit and
  # FASP. If a quote appeared, let the normal association load its graph.
  def trend_quote(status)
    association = status.association(:quote)
    if !association.loaded? && !Quote.current_scope && !Quote.global_current_scope && !Quote.default_scopes? &&
       HomeTimelineDatabase.status_creation_reader_available?(Status)
      exists = HomeTimelineDatabase.with { |db| Queries::TrendQuoteExists.call(db, id: status.id) }
      association.target = nil if exists == false
    end
    status.quote
  end

  def response_options
    # A quote read by Trends is part of the stock status snapshot even if the
    # row was deleted before rendering. Do not replace the association.
    return {} unless available? && !@status.association(:quote).target

    row = HomeTimelineDatabase.with do |db|
      Queries::WriteRenderInputs.call(db, id: @status.id, author_id: @author.id,
                                         conversation_id: @status.conversation_id, application_id: @status.application_id)
    end
    # A new association may require stock rendering. Never replay the action.
    return {} unless row

    preload_status(row)
    preload_author(row)
    { relationships: NativeWriteStatusRelationships.new(@status, @viewer, preloaded_render: true),
      home_status_page: true, home_render_reads: HomeStatusRenderReads }
  end

  private

  def with_policy(relations)
    @viewer.use_preloaded_relations!(relations)
    yield
  ensure
    @viewer.use_preloaded_relations!(nil)
  end

  def preload_status(row)
    { application: Doorkeeper::Application, conversation: Conversation }.each do |name, model|
      NativeApiAuth.preload(@status, name, NativeApiAuth.instantiate(model, row.public_send(name)))
    end
    stat = NativeApiAuth.instantiate(StatusStat, row.status_stat) || StatusStat.new(status: @status)
    NativeApiAuth.preload(@status, :status_stat, stat)
    %i(active_mentions media_attachments tagged_objects tags).each { |name| @status.association(name).target = [] }
    %i(preloadable_poll preview_cards_status quote reblog).each { |name| @status.association(name).target = nil }
  end

  def preload_author(row)
    stat = NativeApiAuth.instantiate(AccountStat, row.account_stat) || AccountStat.new(account: @author)
    NativeApiAuth.preload(@author, :account_stat, stat)
    user = NativeApiAuth.instantiate(User, row.author_user)
    NativeApiAuth.preload(@author, :user, user)
    NativeApiAuth.preload(user, :role, NativeApiAuth.instantiate(UserRole, row.author_role)) if user&.role_id
  end
end

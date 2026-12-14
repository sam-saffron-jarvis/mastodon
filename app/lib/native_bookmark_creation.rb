# frozen_string_literal: true

# Standalone adapter for a kept public local root with a small serializer graph.
# The controller still runs StatusPolicy, Doorkeeper and require_user! in
# their stock callback order. No write takes place during admission.
class NativeBookmarkCreation
  Queries = NativeBookmarkCreationQueries
  private_constant :Queries

  attr_reader :status

  # Let StatusPolicy decide when to load the author and whether to check a
  # block. Those reads must not share the earlier status snapshot.
  class ShowPolicy < StatusPolicy
    private

    def author
      association = record.association(:account)
      NativeBookmarkCreation.preload_show_author(record) unless association.loaded? || association.target
      super
    end

    def author_blocking?
      if author.local? && current_account.local? && !current_account.instance_variable_get(:@preloaded_relations)
        blocked = NativeBookmarkCreation.show_blocked?(author.id, current_account.id)
        return blocked unless blocked.nil?
      end

      super
    end
  end

  def self.load(id, viewer)
    return unless id.is_a?(String) && /\A[1-9][0-9]{0,18}\z/.match?(id) && id.to_i < (2**63)
    return unless viewer.instance_of?(Account) && viewer.local? && supported_models?

    # A read that could not run still falls back to Rails. A successful miss
    # is the result of the stock kept-status read at this callback boundary.
    result = HomeTimelineDatabase.read_status_creation(Status) { |db| [Queries::Root.call(db, id: id.to_i)] }
    return unless result

    row = result.first
    raise Mastodon::Persistence::RecordNotFound unless row

    new(row, viewer)
  end

  def supported_root?
    !@simple_render_graph.nil?
  end

  def self.preload_show_author(status)
    return unless !Status.respond_to?(:plain_record?) && Status.respond_to?(:connection_pool)
    return if Account.current_scope || Account.global_current_scope || Account.default_scopes? || Status.reflect_on_association(:account).has_scope?

    # Distinguish a missing account from a typed read that could not run.
    result = HomeTimelineDatabase.read_status_creation(Account) { |db| [Queries::ShowAuthor.call(db, id: status.account_id)] }
    return unless result

    NativeApiAuth.preload(status, :account, NativeApiAuth.instantiate(Account, result.first&.attributes))
  end

  def self.show_blocked?(author_id, viewer_id)
    return if Block.current_scope || Block.global_current_scope || Block.default_scopes? || Account.reflect_on_association(:block_relationships).has_scope?

    HomeTimelineDatabase.read_status_creation(Block) { |db| Queries::ShowBlocked.call(db, author_id:, viewer_id:) }
  end

  def self.supported_models?
    return false unless !Status.respond_to?(:plain_record?) && defined?(ApplicationRecord) && ApplicationRecord.respond_to?(:connection_pool) && Status.respond_to?(:connection_pool)
    pool = ApplicationRecord.connection_pool
    # The stock default scope only orders and excludes discarded statuses.
    return false unless Status.connection_pool.equal?(pool) && !Status.current_scope && !Status.global_current_scope && Status.default_scopes.one? && Status.discard_column == :deleted_at

    [Account, AccountStat, Block, Conversation, Doorkeeper::Application, Follow, MediaAttachment, Mention,
     PreviewCard, PreviewCardsStatus, Quote, Setting, StatusPin, StatusStat, Tag, TaggedObject, User, UserRole].all? do |model|
      model.connection_pool.equal?(pool) && model.current_scope.nil? && !model.default_scopes?
    end
  end
  private_class_method :supported_models?

  def initialize(row, viewer)
    @viewer = viewer
    @status = NativeApiAuth.instantiate(Status, row.to_h.except(:simple_render_graph).stringify_keys)
    @simple_render_graph = row.simple_render_graph
  end

  def supported_render?
    return false unless @simple_render_graph && !@status.poll_id

    # Use the account loaded and checked by show?, never an earlier account
    # snapshot or a later reload. Unexpected policy paths render on stock.
    association = @status.association(:account)
    return false unless association.loaded?

    @author = association.target
    @author.instance_of?(Account) && @author.local? && @author.id != -99 && !@author.moved? && !profile_or_status_needs_entity_cache?
  end

  def response_options
    @render = HomeTimelineDatabase.with do |db|
      Queries::RenderInputs.call(db, id: @status.id, author_id: @author.id, viewer_id: @viewer.id,
                                     conversation_id: @status.conversation_id, application_id: @status.application_id)
    end
    # A concurrent new association can require the stock renderer. The
    # bookmark has already committed; do not re-run the controller action.
    return {} unless @render

    preload_status
    role = preload_author
    @viewer.use_preloaded_relations!(following: { @author.id => @render.viewer_follows_author })
    @author.use_preloaded_relations!(following: { @viewer.id => @render.author_follows_viewer })
    relationships = NativeWriteStatusRelationships.new(@status, @viewer, preloaded_render: true)
    { relationships:, home_status_page: true, everyone_role_loader: -> { role } }
  end

  private

  # Do not change the profile formatter's lookup/cache semantics on a cold
  # request. The normal serializer handles those profiles and emoji posts.
  def profile_or_status_needs_entity_cache?
    fields = @author.fields
    profile_text = [@author.note, @author.display_name, fields.map(&:name), fields.map(&:value)].join(' ')
    CustomEmoji::SCAN_RE.match?([@status.spoiler_text, @status.text].join(' ')) ||
      CustomEmoji::SCAN_RE.match?(profile_text) ||
      [@author.note, *fields.map(&:value)].any? { |text| text.present? && TextFormatter.new(text).entities.any? { |entity| entity[:screen_name] } }
  end

  def preload_status
    { application: Doorkeeper::Application, conversation: Conversation }.each do |name, model|
      NativeApiAuth.preload(@status, name, NativeApiAuth.instantiate(model, @render.public_send(name)))
    end
    stat = NativeApiAuth.instantiate(StatusStat, @render.status_stat) || StatusStat.new(status: @status)
    NativeApiAuth.preload(@status, :status_stat, stat)
    %i(active_mentions media_attachments tagged_objects tags).each { |name| @status.association(name).target = [] }
    %i(preloadable_poll preview_cards_status quote reblog).each { |name| @status.association(name).target = nil }
  end

  def preload_author
    stat = NativeApiAuth.instantiate(AccountStat, @render.account_stat) || AccountStat.new(account: @author)
    NativeApiAuth.preload(@author, :account_stat, stat)
    user = NativeApiAuth.instantiate(User, @render.author_user)
    NativeApiAuth.preload(@author, :user, user)
    role = NativeApiAuth.instantiate(UserRole, @render.author_role)
    NativeApiAuth.preload(user, :role, role) if user&.role_id
    role
  end
end

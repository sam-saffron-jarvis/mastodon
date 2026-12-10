# frozen_string_literal: true

module Account::Interactions
  extend ActiveSupport::Concern

  included do
    # Follow relations
    before_destroy -> { FollowRequests.destroy_outgoing!(id) }

    with_options class_name: 'Follow', dependent: :destroy do
      has_many :active_relationships,  foreign_key: 'account_id', inverse_of: :account
      has_many :passive_relationships, foreign_key: 'target_account_id', inverse_of: :target_account
    end

    has_many :following, -> { order(follows: { id: :desc }) }, through: :active_relationships,  source: :target_account
    has_many :followers, -> { order(follows: { id: :desc }) }, through: :passive_relationships, source: :account

    with_options class_name: 'SeveredRelationship', dependent: :destroy do
      has_many :severed_relationships, foreign_key: 'local_account_id', inverse_of: :local_account
      has_many :remote_severed_relationships, foreign_key: 'remote_account_id', inverse_of: :remote_account
    end

    # Keep the retired tag_follows dependency in its original callback slot.
    before_destroy -> { TagFollows.destroy_dependents(account_id: id) }

    # Block relationships
    with_options class_name: 'Block', dependent: :destroy do
      has_many :block_relationships, foreign_key: 'account_id', inverse_of: :account
      has_many :blocked_by_relationships, foreign_key: :target_account_id, inverse_of: :target_account
    end
    has_many :blocking, -> { order(blocks: { id: :desc }) }, through: :block_relationships, source: :target_account
    has_many :blocked_by, -> { order(blocks: { id: :desc }) }, through: :blocked_by_relationships, source: :account

    # Mute relationships (SQL-backed, see NativeMute). The retired model owned
    # both dependent destroys; keep their teardown slot and cache invalidation.
    before_destroy -> { NativeMute.destroy_for_account(self) }
    has_many :domain_blocks, class_name: 'AccountDomainBlock', dependent: :destroy
    # The retired AnnouncementMute dependent destroy keeps its slot.
    before_destroy -> { AnnouncementMutes.delete_for_account(id) }
  end

  def follow!(other_account, reblogs: nil, notify: nil, languages: nil, uri: nil, rate_limit: false, bypass_limit: false, on_native_insert: nil, persist_follow: nil, persist_direct_follow: nil)
    mark_insert = ->(follow) { follow.on_native_insert = on_native_insert } if on_native_insert
    create_options = { show_reblogs: reblogs.nil? || reblogs, notify: notify.nil? ? false : notify, languages: languages, uri: uri, rate_limit: rate_limit, bypass_follow_limit: bypass_limit }
    stock_scope = -> { active_relationships.create_with(create_options) } if persist_direct_follow || persist_follow
    rel = persist_direct_follow&.call(create_options, stock_scope)
    unless rel
      scope = if persist_follow
                # Coalesce the stock scope's alias and metadata checkouts.
                Follow.with_connection(prevent_permanent_checkout: true) { stock_scope.call }
              else
                active_relationships.create_with(create_options)
              end
      pair = { target_account: other_account }
      rel = persist_follow&.call(scope, pair) || scope.find_or_create_by!(pair, &mark_insert)
    end

    rel.show_reblogs = reblogs   unless reblogs.nil?
    rel.notify       = notify    unless notify.nil?
    rel.languages    = languages unless languages.nil?

    if rel.changed?
      # The optional writer is only for an edit. A missing row after the service's
      # following? check may have just been created here by the stock finder.
      written = yield rel if block_given? && !rel.previously_new_record?
      rel.save! unless written
    end

    rel
  end

  def request_follow!(other_account, **)
    FollowRequests.request!(self, other_account, **)
  end

  def block!(other_account, uri: nil)
    block_relationships.create_with(uri: uri)
      .find_or_create_by!(target_account: other_account)
  end

  def mute!(other_account, notifications: nil, duration: 0)
    NativeMute.mute!(self, other_account, notifications: notifications, duration: duration)
  end

  def mute_conversation!(conversation)
    NativeConversationMute.mute(id, conversation)
  end

  def block_domain!(other_domain)
    domain_blocks.find_or_create_by!(domain: other_domain)
  end

  def unfollow!(other_account)
    follow = active_relationships.find_by(target_account: other_account)
    follow&.destroy
  end

  def unblock!(other_account)
    block = block_relationships.find_by(target_account: other_account)
    block&.destroy
  end

  def unmute!(other_account)
    NativeMute.unmute!(self, other_account)
  end

  def unmute_conversation!(conversation)
    NativeConversationMute.unmute(id, conversation)
  end

  def unblock_domain!(other_domain)
    block = domain_blocks.find_by(domain: normalized_domain(other_domain))
    block&.destroy
  end

  def following?(other_account, source: nil, **read_options)
    other_id = other_account.is_a?(Account) ? other_account.id : other_account

    preloaded_relation(:following, other_id) do
      if source
        source.following?(self, other_account, **read_options) { active_relationships.exists?(target_account: other_account) }
      else
        active_relationships.exists?(target_account: other_account)
      end
    end
  end

  def following_anyone?(source: nil)
    return source.following_anyone?(self) { active_relationships.exists? } if source

    active_relationships.exists?
  end

  def not_following_anyone?(**options)
    !following_anyone?(**options)
  end

  def followed_by?(other_account, source: nil)
    other_account.following?(self, source:)
  end

  def blocking?(other_account, source: nil)
    other_id = other_account.is_a?(Account) ? other_account.id : other_account

    preloaded_relation(:blocking, other_id) do
      if source
        source.blocking?(self, other_account) { block_relationships.exists?(target_account: other_account) }
      else
        block_relationships.exists?(target_account: other_account)
      end
    end
  end

  def blocked_by?(other_account, source: nil)
    other_id = other_account.is_a?(Account) ? other_account.id : other_account

    preloaded_relation(:blocked_by, other_id) do
      if source
        source.blocking?(other_account, self) { other_account.block_relationships.exists?(target_account: self) }
      else
        other_account.block_relationships.exists?(target_account: self)
      end
    end
  end

  def domain_blocking?(other_domain, source: nil)
    preloaded_relation(:domain_blocking_by_domain, other_domain) do
      if source
        source.domain_blocking?(self, other_domain) { domain_blocks.exists?(domain: other_domain) }
      else
        domain_blocks.exists?(domain: other_domain)
      end
    end
  end

  def blocking_or_domain_blocking?(other_account)
    return true if blocking?(other_account)
    return false if other_account.domain.blank?

    domain_blocking?(other_account.domain)
  end

  def muting?(other_account)
    other_id = other_account.is_a?(Account) ? other_account.id : other_account

    preloaded_relation(:muting, other_id) do
      NativeMute.muting?(id, other_account)
    end
  end

  # The retired `has_many :muting, through: :mute_relationships` reader, same
  # shape: an Account relation for the accounts this account mutes.
  def muting
    accounts = Account.arel_table
    mutes = NativeMute::TABLE
    Account.joins(accounts.join(mutes).on(mutes[:target_account_id].eq(accounts[:id])).join_sources)
           .where(mutes[:account_id].eq(id))
           .order(mutes[:id].desc)
  end

  def muting_conversation?(conversation)
    NativeConversationMute.muting?(id, conversation)
  end

  def muting_notifications?(other_account)
    NativeMute.muting_notifications?(id, other_account)
  end

  def muting_reblogs?(other_account)
    active_relationships.exists?(target_account: other_account, show_reblogs: false)
  end

  def requested?(other_account, source: nil)
    return source.requested?(self, other_account) { requested?(other_account) } if source

    FollowRequests.requested?(id, other_account.is_a?(Account) ? other_account.id : other_account)
  end

  def favourited?(status)
    FavouriteRepository.exists?(account_id: id, status_id: status.proper.id)
  end

  def bookmarked?(status)
    BookmarkRepository.exists?(account_id: id, status_id: status.proper.id)
  end

  def reblogged?(status)
    status.proper.reblogs.exists?(account: self)
  end

  def pinned?(status)
    status_pins.exists?(status: status)
  end

  def status_matches_filters(status)
    active_filters = FilterCache.for_account(id)
    FilterCache.apply(active_filters, status)
  end

  def followers_for_local_distribution
    followers.local
      .joins(:user)
      .merge(User.signed_in_recently)
  end

  def lists_for_local_distribution
    Lists::List.local_distribution(id)
  end

  def remote_followers_hash(url)
    url_prefix = url[Account::URL_PREFIX_RE]
    return if url_prefix.blank?

    Rails.cache.fetch("followers_hash:#{id}:#{url_prefix}/") do
      digest = "\x00" * 32
      followers.matches_uri_prefix(url_prefix).pluck_each(:uri) do |uri|
        Xorcist.xor!(digest, Digest::SHA256.digest(uri))
      end
      digest.unpack1('H*')
    end
  end

  def local_followers_hash
    Rails.cache.fetch("followers_hash:#{id}:local") do
      digest = "\x00" * 32
      followers.where(domain: nil).pluck_each(:id_scheme, :id, :username) do |id_scheme, id, username|
        uri = id_scheme == 'numeric_ap_id' ? ActivityPub::TagManager.instance.uri_for_account_id(id) : ActivityPub::TagManager.instance.uri_for_username(username)
        Xorcist.xor!(digest, Digest::SHA256.digest(uri))
      end
      digest.unpack1('H*')
    end
  end

  def normalized_domain(domain)
    TagManager.instance.normalize_domain(domain)
  end

  private

  def preloaded_relation(type, key)
    @preloaded_relations && @preloaded_relations[type] ? @preloaded_relations[type][key].present? : yield
  end
end

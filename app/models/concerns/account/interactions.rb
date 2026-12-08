# frozen_string_literal: true

module Account::Interactions
  extend ActiveSupport::Concern

  included do
    # Follow relations
    has_many :follow_requests, dependent: :destroy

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

    # Hashtag follows
    has_many :tag_follows, inverse_of: :account, dependent: :destroy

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

  def follow!(other_account, reblogs: nil, notify: nil, languages: nil, uri: nil, rate_limit: false, bypass_limit: false)
    rel = active_relationships.create_with(show_reblogs: reblogs.nil? || reblogs, notify: notify.nil? ? false : notify, languages: languages, uri: uri, rate_limit: rate_limit, bypass_follow_limit: bypass_limit)
      .find_or_create_by!(target_account: other_account)

    rel.show_reblogs = reblogs   unless reblogs.nil?
    rel.notify       = notify    unless notify.nil?
    rel.languages    = languages unless languages.nil?

    rel.save! if rel.changed?

    rel
  end

  def request_follow!(other_account, reblogs: nil, notify: nil, languages: nil, uri: nil, rate_limit: false, bypass_limit: false)
    rel = follow_requests.create_with(show_reblogs: reblogs.nil? || reblogs, notify: notify.nil? ? false : notify, uri: uri, languages: languages, rate_limit: rate_limit, bypass_follow_limit: bypass_limit)
      .find_or_create_by!(target_account: other_account)

    rel.show_reblogs = reblogs   unless reblogs.nil?
    rel.notify       = notify    unless notify.nil?
    rel.languages    = languages unless languages.nil?

    rel.save! if rel.changed?

    rel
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

  def following?(other_account)
    other_id = other_account.is_a?(Account) ? other_account.id : other_account

    preloaded_relation(:following, other_id) do
      active_relationships.exists?(target_account: other_account)
    end
  end

  def following_anyone?
    active_relationships.exists?
  end

  def not_following_anyone?
    !following_anyone?
  end

  def followed_by?(other_account)
    other_account.following?(self)
  end

  def blocking?(other_account)
    other_id = other_account.is_a?(Account) ? other_account.id : other_account

    preloaded_relation(:blocking, other_id) do
      block_relationships.exists?(target_account: other_account)
    end
  end

  def blocked_by?(other_account)
    other_id = other_account.is_a?(Account) ? other_account.id : other_account

    preloaded_relation(:blocked_by, other_id) do
      other_account.block_relationships.exists?(target_account: self)
    end
  end

  def domain_blocking?(other_domain)
    preloaded_relation(:domain_blocking_by_domain, other_domain) do
      domain_blocks.exists?(domain: other_domain)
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

  def requested?(other_account)
    follow_requests.exists?(target_account: other_account)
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

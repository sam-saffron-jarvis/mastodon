# frozen_string_literal: true

# One decision for live delivery and feed backfills. Live jobs own a primary
# status snapshot; do not select it again on the policy's read replica.
class FeedMaintenance::Delivery
  def self.live(status, viewer_id, list: nil, tag: false)
    original_id = status.reblog&.account_id
    policy = new(viewer_id, [status], [original_id], list:)
    return policy.tag(status) if tag

    policy.home(status, original_id, reply: status.reply?)
  end

  def self.each_visible(posts, viewer_id, list: nil)
    return if posts.empty?

    policy = new(viewer_id, posts, posts.map(&:original_author_id), list:)
    posts.each { |post| yield post unless policy.home(post, post.original_author_id, reply: post.reply) }
  end

  def initialize(viewer_id, posts, original_ids, list:)
    @viewer_id = viewer_id
    @list = list
    authors = (original_ids + posts.flat_map { |post| [post.account_id, post.in_reply_to_account_id] }).compact.uniq
    ids = posts.flat_map { |post| [post.id, post.reblog_of_id] }.compact.uniq
    rules, excluded = Status.read do |db|
      db.pipeline do |batch|
        [batch.call(FeedMaintenance::Queries::DeliveryRules, viewer_id:, ids: authors, list_id: list&.id),
         batch.call(FeedMaintenance::Queries::ExcludedMentions, viewer_id:, ids:)]
      end
    end
    @rules = rules.value
    @excluded_mentions = excluded.value.to_set
  end

  def home(post, original_id, reply:)
    return if post.account_id == @viewer_id
    return :filter if reply && (!post.in_reply_to_id || !post.in_reply_to_account_id)

    author = @rules.fetch(post.account_id)
    return :skip_home if !@list && author.exclusive
    return :filter if author.languages.present? && post.language.present? && !author.languages.include?(post.language)
    return :filter if author.excluded || author.blocked_by || @excluded_mentions.include?(post.id)

    if post.reblog_of_id
      return :filter unless original_id

      original = @rules.fetch(original_id)
      return :filter if original.excluded || @excluded_mentions.include?(post.reblog_of_id)
      return :filter if !reply && (author.hide_boosts || original.blocked_by || original.blocked_domain)
    end

    :filter if reply && !reply_visible?(post)
  end

  def tag(post)
    author = @rules.fetch(post.account_id)
    :filter if post.account_id == @viewer_id || author.excluded || author.blocked_by || author.blocked_domain || @excluded_mentions.include?(post.id)
  end

  private

  def reply_visible?(post)
    target = post.in_reply_to_account_id
    return true if target == @viewer_id || target == post.account_id

    rule = @rules.fetch(target)
    return rule.following if !@list || @list.show_followed?

    @list.show_list? && rule.listed
  end
end

# frozen_string_literal: true

module Account::InteractionPolicyConcern
  def feature_interaction_policy
    InteractionPolicy.new(feature_approval_policy.to_i)
  end

  def feature_policy_as_keys(kind)
    raise ArgumentError unless kind.in?(%i(automatic manual))
    return local_feature_policy(kind) if local?

    feature_interaction_policy.send(kind).as_keys
  end

  def feature_policy_for_account(other_account, follow_source: nil)
    return :denied if other_account.nil? || (local? && !discoverable?)
    return locked? && !followed_by?(other_account, source: follow_source) && self != other_account ? :denied : :automatic if local?
    return :automatic if self == other_account
    return :missing if feature_approval_policy.zero?

    automatic_policy = feature_interaction_policy.automatic
    following_self = nil
    followed_by_self = nil
    return :automatic if automatic_policy.public?

    if automatic_policy.followers?
      following_self = followed_by?(other_account, source: follow_source)
      return :automatic if following_self
    end
    if automatic_policy.following?
      followed_by_self = following?(other_account, source: follow_source)
      return :automatic if followed_by_self
    end
    manual_policy = feature_interaction_policy.manual
    return :manual if manual_policy.public?

    if manual_policy.followers?
      following_self = followed_by?(other_account, source: follow_source) if following_self.nil?
      return :manual if following_self
    end
    if manual_policy.following?
      followed_by_self = following?(other_account, source: follow_source) if followed_by_self.nil?
      return :manual if followed_by_self
    end
    return :unknown if [automatic_policy, manual_policy].any?(&:unsupported_policy?)

    :denied
  end

  def local_feature_policy(kind)
    return [] if kind == :manual || !discoverable?

    [locked? ? :followers : :public]
  end
  private :local_feature_policy

  def featureable_by?(other_account)
    return discoverable? && (!locked? || followed_by?(other_account) || other_account.id == id) if local?

    feature_policy_for_account(other_account).in?(%i(automatic manual))
  end
end

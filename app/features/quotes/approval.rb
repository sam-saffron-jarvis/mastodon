# frozen_string_literal: true

module Quotes::Approval
  def self.for_account(status, viewer, policy, follow_source:)
    decision(status, viewer&.id, policy) do |group|
      if group == :followers
        status.account.followed_by?(viewer, source: follow_source)
      else
        status.account.following?(viewer, source: follow_source)
      end
    end
  end

  # Both the model and preloaded timeline use the same policy. Ask the caller
  # only for the follow directions we need, at most once per decision.
  def self.decision(status, viewer_id, policy)
    return :denied if viewer_id.nil? || status.visibility == 'direct' || status.reblog?
    return :automatic if viewer_id == status.account_id

    automatic = policy.automatic
    return :automatic if automatic.public?

    return :automatic if automatic.followers? && yield(:followers)
    return :automatic if automatic.following? && yield(:following)

    manual = policy.manual
    return :manual if manual.public?
    return :manual if manual.followers? && !automatic.followers? && yield(:followers)
    return :manual if manual.following? && !automatic.following? && yield(:following)
    return :unknown if automatic.unsupported_policy? || manual.unsupported_policy?

    :denied
  end
end

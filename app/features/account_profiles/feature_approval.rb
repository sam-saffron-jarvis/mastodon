# frozen_string_literal: true

module AccountProfiles
  # Only the caller knows which follow snapshot belongs to this render.
  # Evaluate the two directions lazily, once, in automatic-before-manual order.
  class FeatureApproval
    def initialize(author)
      @author = author
      @policy = InteractionPolicy.new(author.feature_approval_policy.to_i) unless author.local?
    end

    def keys(kind)
      raise ArgumentError unless kind.in?(%i(automatic manual))
      return @policy.public_send(kind).as_keys if @policy
      return [] if kind == :manual || !@author.discoverable?

      [@author.locked? ? :followers : :public]
    end

    def render(viewer_id, &follows)
      { automatic: keys(:automatic), manual: keys(:manual), current_user: decision(viewer_id, &follows) }
    end

    def decision(viewer_id)
      return :denied unless viewer_id
      unless @policy
        return :denied unless @author.discoverable?
        return :denied if @author.locked? && !yield(:followers) && @author.id != viewer_id

        return :automatic
      end
      return :automatic if viewer_id == @author.id
      return :missing if @author.feature_approval_policy.zero?

      automatic = @policy.automatic
      return :automatic if automatic.public?
      return :automatic if automatic.followers? && yield(:followers)
      return :automatic if automatic.following? && yield(:following)

      manual = @policy.manual
      return :manual if manual.public?
      return :manual if manual.followers? && !automatic.followers? && yield(:followers)
      return :manual if manual.following? && !automatic.following? && yield(:following)
      return :unknown if automatic.unsupported_policy? || manual.unsupported_policy?

      :denied
    end
  end
end

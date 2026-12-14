# frozen_string_literal: true

class InstanceFilter
  KEYS = %i(
    limited
    by_domain
    availability
  ).freeze

  attr_reader :params

  def initialize(params)
    @params = params
  end

  def results
    scope = Instance.order(accounts_count: :desc)

    params.each do |key, value|
      scope.merge!(scope_for(key, value.to_s.strip)) if value.present?
    end

    scope
  end

  private

  def scope_for(key, value)
    case key.to_s
    when 'limited'
      Instance.joins('INNER JOIN domain_blocks ON domain_blocks.domain = instances.domain').reorder('domain_blocks.id DESC')
    when 'allowed'
      Instance.joins('INNER JOIN domain_allows ON domain_allows.domain = instances.domain').reorder('domain_allows.id DESC')
    when 'by_domain'
      Instance.matches_domain(value)
    when 'availability'
      availability_scope(value)
    else
      raise Mastodon::InvalidParameterError, "Unknown filter: #{key}"
    end
  end

  def availability_scope(value)
    case value
    when 'failing'
      Instance.where(domain: DeliveryFailureTracker.warning_domains)
    when 'unavailable'
      Instance.joins('INNER JOIN unavailable_domains ON unavailable_domains.domain = instances.domain')
    else
      raise Mastodon::InvalidParameterError, "Unknown availability: #{value}"
    end
  end
end

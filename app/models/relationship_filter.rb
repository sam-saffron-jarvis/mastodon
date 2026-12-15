# frozen_string_literal: true

class RelationshipFilter
  KEYS = %i(
    relationship
    status
    by_domain
    activity
    order
    location
  ).freeze

  IGNORED_PARAMS = %w(relationship page).freeze

  attr_reader :params, :account

  def initialize(account, params)
    @account = account
    @params  = params

    set_defaults!
  end

  def results
    scope = relationship_scope(params['relationship'].to_s.strip)

    params.each do |key, value|
      next if IGNORED_PARAMS.include?(key.to_s) || value.blank?

      scope = apply_filter(scope, key.to_s, value.to_s.strip)
    end

    scope
  end

  private

  def set_defaults!
    params['relationship'] = 'following' if params['relationship'].blank?
    params['order']        = 'recent' if params['order'].blank?
  end

  def relationship_scope(value)
    case value
    when 'following'
      account.following
    when 'followed_by'
      account.followers
    when 'mutual'
      account.mutual_followers
    when 'invited'
      Account::Collection.new(parts: [:invited_by], binds: { inviter_id: account.user&.id }).recent
    else
      raise Mastodon::InvalidParameterError, "Unknown relationship: #{value}"
    end
  end

  def apply_filter(scope, key, value)
    case [key, value]
    in ['by_domain', String]
      scope.with_domain(value)
    in ['location', 'local']
      scope.local
    in ['location', 'remote']
      scope.remote
    in ['status', 'moved']
      scope.not(moved_to_account_id: nil)
    in ['status', 'primary']
      scope.moved_null
    in ['order', 'active']
      scope.order(:recent_status)
    in ['order', 'recent']
      scope
    in ['activity', 'dormant']
      scope.dormant
    else
      raise Mastodon::InvalidParameterError, "Unknown #{key}: #{value}"
    end
  end
end

# frozen_string_literal: true

class AccountFilter
  KEYS = %i(
    origin
    status
    role_ids
    username
    by_domain
    display_name
    email
    ip
    invited_by
    order
  ).freeze

  IGNORED_PARAMS = %w(page).freeze

  attr_reader :params

  def initialize(params)
    @params = params.to_h.symbolize_keys
  end

  def results
    scope = Account.includes(:account_stat, user: [:ips, :invite_request]).without_instance_actor

    relevant_params.each do |key, value|
      next if IGNORED_PARAMS.include?(key.to_s)

      scope.merge!(scope_for(key, value)) if value.present?
    end

    scope
  end

  private

  def relevant_params
    filters = params.dup
    # The last explicit domain predicate wins; a remote origin is redundant
    # when an exact remote domain is present.
    if filters[:by_domain].present? && filters[:origin].present?
      if filters[:origin] == 'remote' || (filters[:origin] == 'local' && filters.keys.index(:origin) < filters.keys.index(:by_domain))
        filters.delete(:origin)
      elsif filters[:origin] == 'local'
        filters.delete(:by_domain)
      end
    end
    filters
  end

  def scope_for(key, value)
    case key.to_s
    when 'origin'
      origin_scope(value)
    when 'role_ids'
      role_scope(value)
    when 'status'
      status_scope(value)
    when 'by_domain'
      Account.where(domain: value.to_s.strip)
    when 'username'
      Account.matches_username(value.to_s.strip.delete_prefix('@'))
    when 'display_name'
      Account.matches_display_name(value.to_s.strip)
    when 'email'
      Account::Collection.new(parts: [:user_email], binds: { user_email: "#{value.to_s.strip}%" })
    when 'ip'
      valid_ip?(value) ? Account::Collection.new(parts: [:user_ip], binds: { ip: value.to_s }) : Account.where(id: [])
    when 'invited_by'
      invited_by_scope(value)
    when 'order'
      order_scope(value)
    else
      raise Mastodon::InvalidParameterError, "Unknown filter: #{key}"
    end
  end

  def origin_scope(value)
    case value.to_s
    when 'local'
      Account.local
    when 'remote'
      Account.remote
    else
      raise Mastodon::InvalidParameterError, "Unknown origin: #{value}"
    end
  end

  def status_scope(value)
    case value.to_s
    when 'active'
      Account.without_suspended
    when 'pending'
      Account::Collection.new(parts: [:user_pending])
    when 'suspended'
      Account.suspended
    when 'disabled'
      Account::Collection.new(parts: [:user_disabled]).without_suspended
    when 'silenced'
      Account.silenced
    when 'sensitized'
      Account.sensitized
    else
      raise Mastodon::InvalidParameterError, "Unknown status: #{value}"
    end
  end

  def order_scope(value)
    case value.to_s
    when 'active'
      Account.by_recent_activity
    when 'recent'
      Account.recent
    else
      raise Mastodon::InvalidParameterError, "Unknown order: #{value}"
    end
  end

  def invited_by_scope(value)
    Account::Collection.new(parts: [:invited_by], binds: { inviter_id: value.to_i })
  end

  def role_scope(value)
    Account::Collection.new(parts: [:user_role], binds: { role_ids: Array(value).map(&:to_i) })
  end

  def valid_ip?(value)
    IPAddr.new(value.to_s) && true
  rescue IPAddr::InvalidAddressError
    false
  end
end

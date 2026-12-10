# frozen_string_literal: true

class StatusFilter
  attr_reader :status, :account

  def initialize(status, account, quote_render: nil)
    @status              = status
    @account             = account
    @quote_render        = quote_render
  end

  def filtered?
    return false if !account.nil? && account.id == status.account_id

    blocked_by_policy? || (account_present? && filtered_status?) || silenced_account?
  end

  def filter_state_for_quote
    if !account.nil? && account.id == status.account_id
      nil
    elsif blocked_by_policy?
      'unauthorized'
    elsif account_present? && blocking_domain?
      'blocked_domain'
    elsif account_present? && blocking_account?
      'blocked_account'
    elsif account_present? && muting_account?
      'muted_account'
    end
  end

  private

  def account_present?
    !account.nil?
  end

  def filtered_status?
    blocking_account? || blocking_domain? || muting_account?
  end

  def blocking_account?
    return @quote_render.blocking?(account, status) if @quote_render

    account.blocking?(status.account_id)
  end

  def blocking_domain?
    return @quote_render.domain_blocking?(account, status.account_domain) if @quote_render

    account.domain_blocking?(status.account_domain)
  end

  def muting_account?
    return @quote_render.muting?(account, status) { account.muting?(status.account_id) } if @quote_render

    account.muting?(status.account_id)
  end

  def silenced_account?
    status_account_silenced? && !account_following_status_account?
  end

  def status_account_silenced?
    status.account.silenced?
  end

  def account_following_status_account?
    account&.following?(status.account_id)
  end

  def blocked_by_policy?
    !policy_allows_show?
  end

  def policy_allows_show?
    return @quote_render.policy_allows_show?(account, status) if @quote_render

    StatusPolicy.new(account, status).show?
  end
end

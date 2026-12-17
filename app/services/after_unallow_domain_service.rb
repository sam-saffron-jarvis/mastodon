# frozen_string_literal: true

class AfterUnallowDomainService < BaseService
  def call(domain)
    return if domain.blank?

    AccountLifecycle.each_unallowed_domain_account(domain) do |account|
      DeleteAccountService.new.call(account, reserve_username: false)
    end
  end
end

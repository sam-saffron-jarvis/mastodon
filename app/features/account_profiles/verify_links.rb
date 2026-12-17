# frozen_string_literal: true

module AccountProfiles
  module VerifyLinks
    REMOTE_DELAY = 10.minutes

    module_function

    def enqueue(account, remote: false)
      return unless account.fields.any?(&:requires_verification?)

      if remote
        VerifyAccountLinksWorker.perform_in(rand(REMOTE_DELAY), account.id)
      else
        VerifyAccountLinksWorker.perform_async(account.id)
      end
    end

    def call(account)
      account.fields.each do |field|
        VerifyLinkService.new.call(field) if field.requires_verification?
      end

      account.save! if account.changed?
    end
  end
end

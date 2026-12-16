# frozen_string_literal: true

class DismissNotificationRequestService < BaseService
  def call(request)
    FilteredNotificationCleanupWorker.perform_async(request.account_id, request.from_account_id)
    NotificationRequests.dismiss!(request)
  end
end

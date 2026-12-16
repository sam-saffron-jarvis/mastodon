# frozen_string_literal: true

class UpdateStatusService < BaseService
  def call(status, account_id, options = {})
    Posting::Edit.call(status, editor_id: account_id, options:)
  end
end

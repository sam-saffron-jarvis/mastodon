# frozen_string_literal: true

module Api::AccountSafetyIndexAuth
  include Api::RequestTokenSnapshot

  private

  def request_snapshot_allowed?
    NativeApiAuth.account_safety_index_request?(request)
  end
end

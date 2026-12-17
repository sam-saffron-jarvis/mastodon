# frozen_string_literal: true

module Api::StatusDetailAuth
  include Api::RequestTokenSnapshot

  private

  def request_snapshot_allowed?
    NativeApiAuth.status_detail_request?(request)
  end
end

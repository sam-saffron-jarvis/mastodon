# frozen_string_literal: true

module Api::StatusInteractionAuth
  include Api::RequestTokenSnapshot

  private

  def request_snapshot_allowed?
    NativeStatusInteractionAccounts.request?(request)
  end
end

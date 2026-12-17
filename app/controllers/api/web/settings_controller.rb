# frozen_string_literal: true

class Api::Web::SettingsController < Api::Web::BaseController
  before_action :require_user!

  def update
    data = params[:data]
    WebSettings.replace!(current_user, data.is_a?(ActionController::Parameters) ? data.to_unsafe_h : data)
    render_empty
  end
end

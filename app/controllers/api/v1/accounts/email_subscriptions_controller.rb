# frozen_string_literal: true

class Api::V1::Accounts::EmailSubscriptionsController < Api::BaseController
  before_action :set_account
  before_action :require_feature_enabled!
  before_action :require_account_permissions!

  def create
    EmailSubscription.create!(account_id: @account.id, email: params[:email], locale: I18n.locale)
    render_empty
  rescue Mastodon::Persistence::RecordInvalid => e
    render json: ValidationErrorFormatter.new(e).as_json, status: 422
  end

  private

  def set_account
    @account = Account.find_local_by_id!(params[:account_id])
  end

  def require_feature_enabled!
    head 404 unless Rails.application.config.x.email_subscriptions && Setting.email_subscriptions
  end

  def require_account_permissions!
    head 404 if @account.unavailable? || !@account.user_can?(:manage_email_subscriptions) || !@account.user_email_subscriptions_enabled?
  end
end

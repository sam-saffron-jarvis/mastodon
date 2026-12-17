# frozen_string_literal: true

class Admin::EmailSubscriptionsController < Admin::BaseController
  before_action :set_email_subscription, only: :destroy

  def index
    authorize :email_subscription, :index?

    @enabled = Setting.email_subscriptions
    return unless @enabled

    @accounts = EmailSubscription.admin_accounts_with_subscribers
    @roles = UserRole.with_email_subscription_permissions
    @assigned_user_counts = UserRoleAssignments::Counts.for_roles(@roles.map(&:id))
  end

  def destroy
    authorize :email_subscription, :destroy?
    @email_subscription.destroy!
    redirect_to admin_email_subscriptions_account_path(@email_subscription.account_id)
  end

  def disable
    authorize :email_subscription, :disable?
    Setting.email_subscriptions = false
    redirect_to admin_email_subscriptions_path, notice: I18n.t('admin.email_subscriptions.disabled_msg')
  end

  def purge
    authorize :email_subscription, :purge?
    Admin::EmailSubscriptionsPurgeWorker.perform_async
    redirect_to admin_email_subscriptions_path, notice: I18n.t('admin.email_subscriptions.purged_msg')
  end

  private

  def set_email_subscription
    @email_subscription = EmailSubscription.find(params[:id])
  end
end

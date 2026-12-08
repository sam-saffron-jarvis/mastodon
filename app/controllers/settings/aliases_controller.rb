# frozen_string_literal: true

class Settings::AliasesController < Settings::BaseController
  skip_before_action :require_functional!

  before_action :require_not_suspended!
  before_action :set_aliases, except: :destroy

  def index
    @alias = AccountAliases::Form.new(account: current_account)
  end

  def create
    @alias = AccountAliases::Form.new(resource_params.merge(account: current_account))

    if @alias.save
      ActivityPub::UpdateDistributionWorker.perform_async(current_account.id)
      redirect_to settings_aliases_path, notice: I18n.t('aliases.created_msg')
    else
      render :index
    end
  end

  def destroy
    AccountAliases.destroy!(current_account, params[:id])
    redirect_to settings_aliases_path, notice: I18n.t('aliases.deleted_msg')
  end

  private

  def resource_params
    params.expect(account_alias: [:acct])
  end

  def set_aliases
    @aliases = AccountAliases.for_account(current_account.id)
  end
end

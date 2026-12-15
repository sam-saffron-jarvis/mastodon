# frozen_string_literal: true

class Api::V1::DirectoriesController < Api::BaseController
  before_action :require_enabled!
  before_action :set_accounts

  def show
    cache_if_unauthenticated!
    render json: @accounts, each_serializer: REST::AccountSerializer
  end

  private

  def require_enabled!
    not_found unless Setting.profile_directory
  end

  def set_accounts
    with_read_replica do
      directory = AccountProfiles::Directory.new(current_account, local: truthy_param?(:local), order: params[:order])
      @accounts = directory.page(limit: limit_param(DEFAULT_ACCOUNTS_LIMIT), offset: [params[:offset].to_i, 0].max)
    end
  end
end

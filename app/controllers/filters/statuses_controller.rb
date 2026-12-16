# frozen_string_literal: true

class Filters::StatusesController < ApplicationController
  layout 'admin'

  before_action :authenticate_user!
  before_action :set_filter, only: :batch

  PER_PAGE = 20

  def index
    @status_rule_page = ::Filters::SettingsStatusPage.load(current_account.id, params[:filter_id], page: params[:page], limit: PER_PAGE)
    @status_filters = @status_rule_page.rules
    @status_filter_batch_action = Form::StatusFilterBatchAction.new
  end

  def batch
    @status_filter_batch_action = Form::StatusFilterBatchAction.new(status_filter_batch_action_params.merge(current_account: current_account, filter_id: params[:filter_id], type: action_from_button))
    @status_filter_batch_action.save!
  rescue ActionController::ParameterMissing
    flash[:alert] = I18n.t('admin.statuses.no_status_selected')
  ensure
    redirect_to edit_filter_path(@filter)
  end

  private

  def set_filter
    @filter = filter_repository.find(params[:filter_id], rules: false)
  end

  def filter_repository
    @filter_repository ||= FilterRepository.new(current_account)
  end

  def status_filter_batch_action_params
    params.expect(form_status_filter_batch_action: [status_filter_ids: []])
  end

  def action_from_button
    'remove' if params[:remove]
  end
end

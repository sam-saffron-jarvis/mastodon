# frozen_string_literal: true

class Admin::Disputes::AppealsController < Admin::BaseController
  before_action :set_appeal, except: :index

  def index
    authorize :appeal, :index?

    @pending_appeals_count = Appeal.pending_count
    @appeals = Admin::AppealFilter.new(filter_params.with_defaults(status: 'pending')).page(params[:page])
  end

  def approve
    authorize @appeal, :approve?
    ApproveAppealService.new.call(@appeal, current_account) { log_action :approve, @appeal }
    redirect_to admin_disputes_strike_path(@appeal.strike)
  end

  def reject
    authorize @appeal, :reject?
    ApplicationRecord.transaction do
      @appeal.reject!(current_account)
      log_action :reject, @appeal
    end
    UserMailer.appeal_rejected(@appeal.account.user, @appeal).deliver_later
    redirect_to admin_disputes_strike_path(@appeal.strike)
  end

  private

  def filter_params
    params.slice(:page, *Admin::AppealFilter::KEYS).permit(:page, *Admin::AppealFilter::KEYS)
  end

  def set_appeal
    @appeal = Appeal.find(params[:id])
  end
end

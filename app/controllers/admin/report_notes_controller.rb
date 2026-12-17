# frozen_string_literal: true

module Admin
  class ReportNotesController < BaseController
    before_action :set_report_note, only: [:destroy]

    def create
      authorize :report_note, :create?

      attributes = resource_params
      @report = Report.find(attributes.require(:report_id))
      @report_note = ReportNote.new(content: attributes[:content], report: @report, account: current_account)

      if @report_note.save
        if params[:create_and_resolve]
          @report.resolve!(current_account)
          log_action :resolve, @report
        elsif params[:create_and_unresolve]
          @report.unresolve!
          log_action :reopen, @report
        end

        redirect_to after_create_redirect_path, notice: I18n.t('admin.report_notes.created_msg')
      else
        @report_notes = ReportNote.for_report_review(@report.id)
        @action_logs  = @report.history
        @form         = Admin::StatusBatchAction.new
        @statuses     = @report.statuses_for_review
        @collections  = @report.reported_collections
        @collection_form = Admin::CollectionBatchAction.new

        render 'admin/reports/show'
      end
    end

    def destroy
      authorize @report_note, :destroy?
      @report_note.destroy!
      redirect_to admin_report_path(@report_note.report_id), notice: I18n.t('admin.report_notes.destroyed_msg')
    end

    private

    def after_create_redirect_path
      if params[:create_and_resolve]
        admin_reports_path
      else
        admin_report_path(@report)
      end
    end

    def resource_params
      params
        .expect(report_note: [:content, :report_id])
    end

    def set_report_note
      @report_note = ReportNote.find(params[:id])
    end
  end
end

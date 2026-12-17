# frozen_string_literal: true

class Admin::TermsOfService::DraftsController < Admin::BaseController
  before_action :set_terms_of_service

  def show
    authorize :terms_of_service, :create?
  end

  def update
    authorize @terms_of_service, :update?

    if InstanceTerms::SaveDraft.call(@terms_of_service, attributes: resource_params, publish: params[:action_type] == 'publish', actor_id: current_account.id)
      redirect_to @terms_of_service.published? ? admin_terms_of_service_index_path : admin_terms_of_service_draft_path
    else
      render :show
    end
  end

  private

  def set_terms_of_service
    @terms_of_service = TermsOfService.latest_draft || TermsOfService.new(text: current_terms_of_service&.text, effective_date: 10.days.from_now)
  end

  def current_terms_of_service
    TermsOfService.latest_live
  end

  def resource_params
    attributes = params.expect(terms_of_service: [:text, :changelog, :effective_date]).to_h
    return attributes unless attributes.key?('effective_date(1i)')

    parts = (1..3).map { |position| attributes.delete("effective_date(#{position}i)").to_i }
    attributes[:effective_date] = Date.new(*parts) if parts.all?(&:positive?) && Date.valid_date?(*parts)
    attributes
  end
end

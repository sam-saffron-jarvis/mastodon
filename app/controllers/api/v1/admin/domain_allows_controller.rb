# frozen_string_literal: true

class Api::V1::Admin::DomainAllowsController < Api::BaseController
  include Authorization
  include AccountableConcern
  include Admin::PermissionsConcern
  include Api::NativeAdminDomainRead

  LIMIT = 100
  MAX_LIMIT = 500

  before_action -> { authorize_if_got_token! :'admin:read', :'admin:read:domain_allows' }, only: [:index, :show]
  before_action -> { authorize_if_got_token! :'admin:write', :'admin:write:domain_allows' }, except: [:index, :show]
  before_action :set_domain_allows, only: :index
  before_action :set_domain_allow, only: [:show, :destroy]

  after_action :verify_authorized
  after_action :insert_pagination_headers, only: :index

  def index
    authorize :domain_allow, :index?
    render json: @domain_allows.map { |row| native_admin_domain_allow_json(row) }
  end

  def show
    authorize @domain_allow, :show?
    render json: native_admin_domain_allow_json(@domain_allow)
  end

  def create
    authorize :domain_allow, :create?

    attributes = resource_params
    @domain_allow = NativeDomainAllow.find_by(domain: attributes[:domain])

    if @domain_allow.nil?
      @domain_allow = NativeDomainAllow::Candidate.new(attributes)
      return render_domain_validation_error unless @domain_allow.save

      log_action :create, @domain_allow
    end

    render json: native_admin_domain_allow_json(@domain_allow)
  end

  def destroy
    authorize @domain_allow, :destroy?
    UnallowDomainService.new.call(@domain_allow)
    log_action :destroy, @domain_allow
    render_empty
  end

  private

  def render_domain_validation_error
    error = Mastodon::Persistence::RecordInvalid.new(@domain_allow)
    render json: { error: error.message }, status: 422
  end

  def set_domain_allows
    limit = limit_param(LIMIT, MAX_LIMIT)
    @domain_allows = NativeDomainAllow.page(limit, params_slice(:max_id, :since_id, :min_id))
  end

  def set_domain_allow
    @domain_allow = NativeDomainAllow.find(params[:id])
  end

  def next_path
    api_v1_admin_domain_allows_url(pagination_params(max_id: pagination_max_id)) if records_continue?
  end

  def prev_path
    api_v1_admin_domain_allows_url(pagination_params(min_id: pagination_since_id)) unless @domain_allows.empty?
  end

  def pagination_collection
    @domain_allows
  end

  def records_continue?
    @domain_allows.size == limit_param(LIMIT, MAX_LIMIT)
  end

  def resource_params
    params.permit(:domain)
  end
end

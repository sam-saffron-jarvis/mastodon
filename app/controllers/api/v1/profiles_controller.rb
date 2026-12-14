# frozen_string_literal: true

class Api::V1::ProfilesController < Api::BaseController
  before_action -> { doorkeeper_authorize! :profile, :read, :'read:accounts' }, except: [:update]
  before_action -> { doorkeeper_authorize! :write, :'write:accounts' }, only: [:update]
  before_action :require_user!

  def show
    @account = current_account
    render json: @account, serializer: REST::ProfileSerializer
  end

  def update
    @account = current_account
    UpdateAccountService.new.call(@account, account_params, raise_error: true)
    ActivityPub::UpdateDistributionWorker.perform_in(ActivityPub::UpdateDistributionWorker::DEBOUNCE_DELAY, @account.id)

    render json: @account, serializer: REST::ProfileSerializer
  rescue Mastodon::Persistence::RecordInvalid => e
    render json: ValidationErrorFormatter.new(e).as_json, status: 422
  end

  def account_params
    params.permit(
      :display_name,
      :note,
      :avatar,
      :avatar_description,
      :header,
      :header_description,
      :locked,
      :bot,
      :discoverable,
      :hide_collections,
      :indexable,
      :show_media,
      :show_media_replies,
      :show_featured,
      attribution_domains: [],
      fields_attributes: [:name, :value]
    )
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_profile_read_auth
    return super if defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request)
    return super unless NativeApiAuth.profile_read_request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_profile_read_auth = true
    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_profile_read_auth && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end
end

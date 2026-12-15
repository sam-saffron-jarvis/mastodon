# frozen_string_literal: true

class Api::V1::Statuses::FavouritesController < Api::V1::Statuses::BaseController
  before_action -> { doorkeeper_authorize! :write, :'write:favourites' }
  before_action :require_user!
  skip_before_action :set_status, only: [:destroy]

  def create
    if @native_favourite
      handled = FavouriteService.new.create_with_native_target(current_account, @native_favourite)
      options = handled ? @native_favourite.response_options : {}
      return render json: @status, serializer: REST::StatusSerializer, **options
    end

    FavouriteService.new.call(current_account, @status, standalone: standalone_favourite_request?)
    render json: @status, serializer: REST::StatusSerializer
  end

  def destroy
    # The API predicts the result; the worker owns the removal transaction.
    native_id = native_unfavourite_status_id
    entry = NativeUnfavouriteReads.find_entry(current_account.id, native_id) if native_id
    fav = entry ? entry.first : FavouriteRepository.find(account_id: current_account.id, status_id: params[:status_id])

    if fav
      status = NativeUnfavouriteReads.load_status(fav.status_id) if native_id
      @status = status || fav.status
      raise Mastodon::Persistence::RecordNotFound unless @status

      count = [@status.favourites_count - 1, 0].max
      UnfavouriteWorker.perform_async(current_account.id, @status.id)
    else
      status = NativeUnfavouriteReads.load_status(native_id) if native_id
      @status = status || Status.find(params[:status_id])
      count = @status.favourites_count
      authorize @status, :show?
    end

    relationships = StatusRelationshipsPresenter.new([@status], current_account.id, favourites_map: { @status.id => false }, attributes_map: { @status.id => { favourites_count: count } })
    render json: @status, serializer: REST::StatusSerializer, relationships: relationships
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end

  private

  def native_unfavourite_status_id
    id = NativeUnfavouriteReads.request_id(request)
    return unless id && current_account.instance_of?(Account) && current_account.persisted? && current_account.local?
    return unless doorkeeper_token&.resource_owner_id == current_user.id

    id
  end

  def doorkeeper_token
    return @doorkeeper_token if defined?(@native_favourite_auth)
    if action_name == 'destroy'
      return super unless NativeApiAuth.request_snapshot_present?(request) && NativeUnfavouriteReads.request_id(request)
    else
      return super unless action_name == 'create' && NativeApiAuth.favourite_creation_request?(request)
    end

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    # Only the token SELECT follows Rack's query-cache snapshot. Fetch the
    # owner on demand and let Doorkeeper and the status callbacks run in order.
    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @doorkeeper_token = @native_api_auth_lookup.token
    @native_favourite_auth = !@doorkeeper_token&.resource_owner_id.nil?
    @doorkeeper_token
  end

  def track_access_token_last_use(token)
    return super unless @native_favourite_auth

    NativeApiAuth.track_status_create_last_use(token, request)
  end

  def set_status
    if !@native_favourite_auth
      return super unless defined?(@native_favourite_auth) && @doorkeeper_token&.resource_owner_id.nil? && current_account.nil?

      status = NativeFavouriteCreation.load_viewerless(request.path_parameters[:status_id])
      return super unless status
      return not_found if status == :missing

      @status = status
      return authorize(@status, :show?, policy_class: NativeFavouriteCreation::ShowPolicy)
    end

    return super unless NativeApiAuth.favourite_creation_connection?

    candidate = NativeFavouriteCreation.load(request.path_parameters[:status_id], current_account)
    return super unless candidate
    return not_found if candidate == :missing

    @status = candidate.status
    # The initial lookup already selected the row for stock policy. Do not
    # replace it with a later status snapshot just because it is unsupported.
    return authorize(@status, :show?) unless candidate.supported_root?

    authorize @status, :show?, policy_class: NativeFavouriteCreation::ShowPolicy
    @native_favourite = candidate if candidate.supported_render?
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end

  def standalone_favourite_request?
    return false unless ENV['QSQL_FAVOURITE_CREATE_EXPERIMENT'] == '1' && request.get_header('HTTP_X_QSQL_WRITE') == '1'
    return false unless request.post? && request.query_string.empty? && request.get_header('HTTP_COOKIE').blank?
    return false unless request.authorization.to_s.match?(/\ABearer \S+\z/i) && doorkeeper_token&.resource_owner_id == current_user.id
    return false unless [nil, '', '0'].include?(request.get_header('CONTENT_LENGTH')) && request.get_header('HTTP_TRANSFER_ENCODING').blank?

    id = request.path_parameters[:status_id]
    id.is_a?(String) && id == @status.id.to_s && request.path_info == "/api/v1/statuses/#{id}/favourite" && request.request_parameters.empty?
  end
end

# frozen_string_literal: true

class Api::V1::Statuses::FavouritesController < Api::V1::Statuses::BaseController
  include Api::NativeWriteExperiment

  before_action -> { doorkeeper_authorize! :write, :'write:favourites' }
  before_action :require_user!
  skip_before_action :set_status, only: [:destroy]

  def create
    if native_favourite?
      json = native_favourite.create(@status) { authorize_with current_account, @status, :favourite? }
      return render json: json if json
    end

    existing = native_write(:status_favourite) do
      next unless @status.local? && !@status.reblog? && params[:status_id] == @status.id.to_s &&
                  [nil, 'json'].include?(params[:format]) && request.query_parameters.empty? && request.request_parameters.empty?

      authorize_with current_account, @status, :favourite?
      Qsql.with { |db| NativeFavouriteQueries::Exists.call(db, account_id: current_account.id, status_id: @status.id) }
    end
    # Fresh favourites still run the full validation, counter, indexing,
    # notification, activity and FASP lifecycle in the stock service/model.
    FavouriteService.new.call(current_account, @status) unless existing
    render json: @status, serializer: REST::StatusSerializer
  end

  def destroy
    if native_favourite?
      json = native_favourite.unfavourite_response do |status, enqueue|
        if enqueue
          UnfavouriteWorker.perform_async(current_account.id, status.id)
        else
          authorize status, :show?
        end
      end
      return render json: json if json
    end

    # This API predicts the result and queues removal; the worker owns the
    # notification destroy, counters, cleanup cursor and federation lifecycle.
    native_write(:status_unfavourite) { nil }
    fav = current_account.favourites.find_by(status_id: params[:status_id])

    if fav
      @status = fav.status
      count = [@status.favourites_count - 1, 0].max
      UnfavouriteWorker.perform_async(current_account.id, @status.id)
    else
      @status = Status.find(params[:status_id])
      count = @status.favourites_count
      authorize @status, :show?
    end

    relationships = StatusRelationshipsPresenter.new([@status], current_account.id, favourites_map: { @status.id => false }, attributes_map: { @status.id => { favourites_count: count } })
    render json: @status, serializer: REST::StatusSerializer, relationships: relationships
  rescue ActiveRecord::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end

  private

  def native_favourite?
    return false unless request.headers['X-Qsql-Native'] == '1' && NativeFavourite.enabled?
    return false if request.query_parameters.any? || (params.keys - %w(controller action status_id)).any?

    id = params[:status_id]
    id.is_a?(String) && id.match?(/\A[1-9]\d{0,18}\z/) && NativeFavourite.valid_id?(id.to_i)
  end

  def native_favourite
    NativeFavourite.new(current_account.id, params[:status_id].to_i)
  end
end

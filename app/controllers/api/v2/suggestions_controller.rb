# frozen_string_literal: true

class Api::V2::SuggestionsController < Api::BaseController
  include Authorization
  include AsyncRefreshesConcern

  before_action -> { doorkeeper_authorize! :read, :'read:accounts' }, only: :index
  before_action -> { doorkeeper_authorize! :write, :'write:accounts' }, except: :index
  before_action :require_user!
  before_action :set_suggestions
  before_action :schedule_fasp_retrieval

  def index
    return if show_native_suggestions

    render json: @suggestions.get(limit_param(DEFAULT_ACCOUNTS_LIMIT), params[:offset].to_i), each_serializer: REST::SuggestionSerializer
  end

  def destroy
    @suggestions.remove(params[:id])
    render_empty
  end

  private

  def show_native_suggestions
    return false unless request.headers['X-Qsql-Native'] == '1'

    ActiveSupport::Notifications.instrument('native.web_client_read', endpoint: :suggestions) do |event|
      reason = native_suggestions_fallback || render_native_suggestions
      event[:path] = reason ? :fallback : :native
      event[:reason] = reason || :supported
      reason.nil?
    end
  end

  def native_suggestions_fallback
    return :unsupported_method unless request.get?
    return :read_replica if replica_enabled? || ApplicationRecord.current_role != ActiveRecord::Base.current_role
    return :unsupported_params unless request.fullpath == '/api/v2/suggestions?limit=20' && (params.keys - %w(controller action limit)).empty? && params[:limit] == '20'
    return :fasp if Mastodon::Feature.fasp_enabled?

    nil
  end

  def render_native_suggestions
    suggestions = NativeSuggestions.load(current_user.account_id, limit: 20)
    return suggestions if suggestions.is_a?(Symbol)

    render json: suggestions, each_serializer: REST::SuggestionSerializer
    nil
  end

  def set_suggestions
    @suggestions = AccountSuggestions.new(current_account)
  end

  def schedule_fasp_retrieval
    return unless Mastodon::Feature.fasp_enabled?
    # Do not schedule a new retrieval if the request is a follow-up
    # to an earlier retrieval
    return if request.headers['Mastodon-Async-Refresh-Id'].present?

    refresh_key = "fasp:follow_recommendation:#{current_account.id}"
    return if AsyncRefresh.new(refresh_key).running?

    add_async_refresh_header(AsyncRefresh.create(refresh_key))

    Fasp::FollowRecommendationWorker.perform_async(current_account.id)
  end
end

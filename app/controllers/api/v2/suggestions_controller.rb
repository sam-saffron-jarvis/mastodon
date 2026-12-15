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

    limit = limit_param(DEFAULT_ACCOUNTS_LIMIT)
    offset = params[:offset].to_i
    if @native_suggestions_auth && request.headers['X-Qsql-Native'] != '1'
      suggestions = @suggestions.get(limit, offset, native: true) do |page|
        payload = NativeSuggestionPage.render(page, viewer_id: current_account.id)
        return render json: payload if payload
      end
    else
      suggestions = @suggestions.get(limit, offset)
    end

    render json: suggestions, each_serializer: REST::SuggestionSerializer
  end

  def destroy
    @suggestions.remove(params[:id])
    render_empty
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_suggestions_auth
    return super if defined?(@native_suggestions_auth)

    @native_suggestions_auth = false
    return super unless action_name == 'index' && NativeApiAuth.suggestions_request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: NativeApiAuth::SUGGESTIONS_PATH, preserve_cached_rows: true)
    return super unless snapshot

    @native_suggestions_auth = true
    if request.get_header('HTTP_X_QSQL_NATIVE_AUTH') == '1'
      ActiveSupport::Notifications.instrument('native.api_auth', path: :native) { @doorkeeper_token = snapshot.lookup.token }
    else
      @doorkeeper_token = snapshot.lookup.token
    end
  end

  def find_bearer_owner(token)
    # Limited federation adds a second functional-user check before OAuth
    # security callbacks. Keep its existing cached policy reads together.
    return super unless @native_suggestions_auth && !limited_federation_mode?

    NativeSuggestionsAuth.owner(token.resource_owner_id) || super
  end

  def track_access_token_last_use(token)
    return super unless @native_suggestions_auth && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end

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
    return :read_replica if replica_enabled? || Mastodon::QsqlRuntime.current_role != :writing
    return :read_replica if defined?(ActiveRecord::Base) && ApplicationRecord.current_role != ActiveRecord::Base.current_role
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

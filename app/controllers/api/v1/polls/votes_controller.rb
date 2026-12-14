# frozen_string_literal: true

class Api::V1::Polls::VotesController < Api::BaseController
  include Authorization

  before_action -> { doorkeeper_authorize! :write, :'write:statuses' }
  before_action :require_user!
  before_action :set_poll

  def create
    choices = vote_params
    VoteService.new.call(current_account, @poll, choices)
    render json: @poll, serializer: REST::PollSerializer
  end

  private

  def doorkeeper_token
    return @doorkeeper_token if @native_poll_vote_auth
    return super if defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request) || !NativePollVote.request?(request)

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @native_poll_vote_auth = true
    @native_api_auth_lookup = snapshot.lookup(status_create: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @native_poll_vote_auth && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end

  def set_poll
    @poll = Poll.find(params[:poll_id])
    authorize @poll.status, :show?
  rescue Mastodon::Persistence::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end

  def vote_params
    params.require(:choices)
  end
end

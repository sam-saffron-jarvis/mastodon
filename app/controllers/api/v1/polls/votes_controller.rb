# frozen_string_literal: true

class Api::V1::Polls::VotesController < Api::BaseController
  include Api::RequestTokenSnapshot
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

  def request_snapshot_allowed?
    NativePollVote.request?(request)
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

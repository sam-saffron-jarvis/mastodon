# frozen_string_literal: true

class Api::V1::Polls::VotesController < Api::BaseController
  include Authorization
  include Api::NativeWriteExperiment

  before_action -> { doorkeeper_authorize! :write, :'write:statuses' }
  before_action :require_user!
  before_action :set_poll

  def create
    choices = vote_params
    # VoteService's Redis lock, per-choice validations and post-commit tally
    # updates are coupled to its local/remote distribution decisions.
    native_write(:poll_vote) { nil }
    VoteService.new.call(current_account, @poll, choices)
    render json: @poll, serializer: REST::PollSerializer
  end

  private

  def set_poll
    @poll = Poll.find(params[:poll_id])
    authorize @poll.status, :show?
  rescue ActiveRecord::RecordNotFound, Mastodon::NotPermittedError
    not_found
  end

  def vote_params
    params.require(:choices)
  end
end

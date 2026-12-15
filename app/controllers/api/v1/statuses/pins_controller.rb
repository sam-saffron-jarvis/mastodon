# frozen_string_literal: true

class Api::V1::Statuses::PinsController < Api::V1::Statuses::BaseController
  include Api::NativeWriteExperiment

  before_action -> { doorkeeper_authorize! :write, :'write:accounts' }
  before_action :require_user!

  def create
    # Preserve StatusPinValidator's combined errors (including the pin limit)
    # and the uniqueness error before serializing or distributing an Add.
    native_write(:status_pin) { nil }
    StatusPin.create!(account: current_account, status: @status)
    distribute_add_activity!
    render json: @status, serializer: REST::StatusSerializer
  end

  def destroy
    # Destroy can rewind the author's cleanup cursor before Remove is sent.
    native_write(:status_unpin) { nil }
    pin = StatusPin.for_pair(account_id: current_account.id, status_id: @status.id)

    if pin
      pin.destroy!
      distribute_remove_activity!
    end

    render json: @status, serializer: REST::StatusSerializer
  end

  include Api::RequestTokenSnapshot

  private

  def request_snapshot_allowed?
    NativeApiAuth.status_pin_request?(request)
  end

  def distribute_add_activity!
    json = ActiveModelSerializers::SerializableResource.new(
      @status,
      serializer: ActivityPub::AddNoteSerializer,
      adapter: ActivityPub::Adapter
    ).as_json

    ActivityPub::RawDistributionWorker.perform_async(json.to_json, current_account.id)
  end

  def distribute_remove_activity!
    json = ActiveModelSerializers::SerializableResource.new(
      @status,
      serializer: ActivityPub::RemoveNoteSerializer,
      adapter: ActivityPub::Adapter
    ).as_json

    ActivityPub::RawDistributionWorker.perform_async(json.to_json, current_account.id)
  end
end

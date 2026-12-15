# frozen_string_literal: true

class Settings::RelayPreferencesController < Settings::BaseController
  before_action :set_account
  before_action :set_relays

  def show
    enabled_ids = RelayPreference.for_account(@account.id).select(&:enabled?).map(&:relay_id)
    @batch = Form::RelayPreferencesBatch.new(relay_ids: enabled_ids, current_account: @account)
  end

  def update
    @batch = Form::RelayPreferencesBatch.new(resource_params.merge(current_account: @account))
    if @batch.save
      redirect_to settings_relay_preferences_path
    else
      render :show, status: 422
    end
  end

  private

  def set_account
    @account = current_account
  end

  def set_relays
    @relays = Relay.enabled.where(requires_opt_in: true).includes(:account)
  end

  def resource_params
    params.expect(form_relay_preferences_batch: [relay_ids: []])
  end
end

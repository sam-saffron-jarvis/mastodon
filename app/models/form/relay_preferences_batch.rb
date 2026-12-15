# frozen_string_literal: true

class Form::RelayPreferencesBatch < Form::BaseBatch
  def relay_ids = @relay_ids || []

  def relay_ids=(values)
    @relay_ids = values.reject { |value| value.blank? || value == '0' }.map do |value|
      Relay.cast_id(value) if value.to_s.match?(/\A[1-9]\d*\z/)
    end.uniq
  end

  def save
    relays = Relay.enabled_opt_in.index_by(&:id)
    unless relay_ids.all? { |id| relays.key?(id) }
      errors.add(:relay_ids, :invalid)
      return false
    end

    preferences = RelayPreference.for_account(current_account.id).select { |preference| relays.key?(preference.relay_id) }
    accounts = Account.by_ids(relays.values.map(&:account_id).uniq).index_by(&:id)

    # Preserve unavailable relay preferences and only adjust relays offered in
    # settings. Block and Undo must target the selected relay actor.
    enabled, disabled = preferences.partition(&:enabled?)
    enabled.each do |preference|
      next if relay_ids.include?(preference.relay_id)

      BlockService.new.call(current_account, accounts.fetch(relays.fetch(preference.relay_id).account_id))
      preference.set_enabled!(false)
    end

    disabled.each do |preference|
      next unless relay_ids.include?(preference.relay_id)

      UnblockService.new.call(current_account, accounts.fetch(relays.fetch(preference.relay_id).account_id))
      preference.set_enabled!(true)
    end

    RelayPreference.opt_in_to_relays!(current_account.id, relay_ids - preferences.map(&:relay_id))
    true
  end
end

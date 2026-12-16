# frozen_string_literal: true

module AccountProfiles
  module Fields
    MAX_REMOTE_FIELDS = 50

    module_function

    def read(account, fields: account[:fields])
      stored_fields(fields).filter_map do |field|
        next unless field.is_a?(Hash) && field['name'].is_a?(String) && field['value'].is_a?(String)

        Account::Field.new(account, field)
      rescue ArgumentError
        nil
      end
    end

    def replace(submitted, previous:)
      original = stored_fields(previous)
      submitted = submitted.to_h.values if !submitted.is_a?(Array) && submitted.respond_to?(:to_h)

      Array(submitted).filter_map do |field|
        name, value = field.to_h.stringify_keys.values_at('name', 'value').map(&:to_s)
        next if name.blank? && value.blank?

        # Verification is tied to the existing value, not to its label or
        # position. Never trust a timestamp supplied in the update.
        match = original.find { |item| item.is_a?(Hash) && item['value'] == value }
        { 'name' => name, 'value' => value, 'verified_at' => match&.fetch('verified_at', nil) }
      end
    end

    def from_attachments(attachments)
      attachments.select { |attachment| attachment.is_a?(Hash) && attachment['type'] == 'PropertyValue' }
                 .take(MAX_REMOTE_FIELDS)
                 .map { |attachment| attachment.slice('name', 'value') }
    end

    def validate(fields, errors:, limit:)
      errors.add(:fields, :too_long, count: limit) if fields.size > limit
      errors.add(:fields, :fields_with_values_missing_labels) if fields.any? { |field| field.name.blank? && field.value.present? }
    end

    def with_empty_slots(account, limit:)
      return if read(account).size >= limit

      existing = stored_fields(account[:fields]).dup
      (limit - existing.size).times { existing << { 'name' => '', 'value' => '' } }
      existing
    end

    def stored_fields(value)
      value.is_a?(Array) ? value : []
    end
    private_class_method :stored_fields
  end
end

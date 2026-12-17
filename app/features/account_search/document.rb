# frozen_string_literal: true

module AccountSearch::Document
  def self.text(account)
    PlainTextFormatter.new(account.note, account.local?).to_s if account.discoverable?
  end

  def self.properties(account)
    [].tap do |properties|
      properties << 'bot' if account.bot?
      properties << 'verified' if account.fields.any?(&:verified?)
      properties << 'discoverable' if account.discoverable?
    end
  end
end

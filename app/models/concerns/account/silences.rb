# frozen_string_literal: true

module Account::Silences
  def silenced? = silenced_at.present?
  def silence!(date = Time.now.utc) = update!(silenced_at: date)
  def unsilence! = update!(silenced_at: nil)
end

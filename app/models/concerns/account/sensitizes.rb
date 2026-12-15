# frozen_string_literal: true

module Account::Sensitizes
  def sensitized? = sensitized_at.present?
  def sensitize!(date = Time.now.utc) = update!(sensitized_at: date)
  def unsensitize! = update!(sensitized_at: nil)
end

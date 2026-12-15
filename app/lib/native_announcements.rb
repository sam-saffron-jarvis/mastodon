# frozen_string_literal: true

# Used only by the request throttle until its announcement selector is removed.
module NativeAnnouncements
  def self.unscoped? = true
end

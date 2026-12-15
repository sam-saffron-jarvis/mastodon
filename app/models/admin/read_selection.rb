# frozen_string_literal: true

# A read-only result whose database snapshot starts on first use, not on
# construction. Pagination is performed by the caller's named query.
class Admin::ReadSelection
  include Enumerable

  def initialize(&load)
    @load = load
  end

  def each(&block)
    return enum_for(:each) unless block

    to_a.each(&block)
  end

  def to_a
    @records ||= @load.call
  end
  alias to_ary to_a

  def ==(other)
    other.respond_to?(:to_ary) && to_a == other.to_ary
  end
end

# frozen_string_literal: true

module NativeAdminRestrictionPayloads
  extend Redisable

  module_function

  def email_domains(rows)
    rows.zip(histories('email_domain_blocks', rows)).map do |row, history|
      { id: row.id.to_s, domain: row.domain, created_at: row.created_at, history:, allow_with_approval: row.allow_with_approval }
    end
  end

  def histories(resource, rows)
    return [] if rows.empty?

    days = rows.map { |row| Trends::History.new(resource, row.id).to_a }
    values = with_redis do |redis|
      redis.pipelined do |pipeline|
        days.each do |history|
          history.each do |day|
            pipeline.pfcount(day.key_for(:accounts))
            pipeline.get(day.key_for(:uses))
          end
        end
      end
    end.each_slice(2)

    days.map do |history|
      history.map do |day|
        accounts, uses = values.next
        { day: day.day.to_i.to_s, accounts: accounts.to_s, uses: uses.to_i.to_s }
      end
    end
  end
end

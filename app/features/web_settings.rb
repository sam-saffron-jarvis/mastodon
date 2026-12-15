# frozen_string_literal: true

# The web client replaces its entire document. Keep the JSON boundary here:
# qsql returns the text projection, not an attribute to encode a second time.
module WebSettings
  module_function

  def fetch(user)
    json = Qsql.with { |db| Queries::Document.call(db, user_id: user.id) }
    JSON.parse(json) if json
  end

  def replace!(user, data)
    # The json bind is encoded by qsql, including scalar strings.
    Qsql.with { |db| Queries::Replace.call(db, user_id: user.id, json: data, now: Time.current) }
  end
end

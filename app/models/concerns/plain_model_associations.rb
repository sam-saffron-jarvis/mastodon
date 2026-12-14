# frozen_string_literal: true

# Explicit support for persisting an unsaved associated record assigned through
# a plain model relationship, matching the belongs_to/has_one autosave behavior
# the models relied on before ActiveRecord was removed.
module PlainModelAssociations
  private

  def remember_association(name, record)
    (@assigned_associations ||= {})[name.to_sym] = record
  end

  def assigned_association(name)
    (@assigned_associations ||= {})[name.to_sym]
  end

  def persist_assigned_association(name, foreign_key)
    record = assigned_association(name)
    return if record.nil? || record.persisted?

    raise Mastodon::Persistence::RecordInvalid, record unless record.save

    public_send(:"#{foreign_key}=", record.id)
  end
end

# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Mastodon::PlainModelSerializer do
  it 'resolves persisted backups, imports, and import rows from Active Job arguments' do
    backup = Fabricate(:backup)
    import = Fabricate(:bulk_import)
    row = Fabricate(:bulk_import_row, bulk_import: import)
    arguments = ActiveJob::Arguments.serialize([backup, import, row])

    expect(ActiveJob::Arguments.deserialize(arguments)).to match([
      have_attributes(class: Backup, id: backup.id, user_id: backup.user_id, persisted?: true),
      have_attributes(class: BulkImport, id: import.id, account_id: import.account_id, persisted?: true),
      have_attributes(class: BulkImportRow, id: row.id, bulk_import_id: import.id, persisted?: true),
    ])
  end
end

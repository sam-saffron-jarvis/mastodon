# frozen_string_literal: true

require 'rails_helper'
require 'mastodon/cli/upgrade'

RSpec.describe Mastodon::CLI::Upgrade do
  subject { cli.invoke(action, arguments, options) }

  let(:cli) { described_class.new }
  let(:arguments) { [] }
  let(:options) { {} }

  it_behaves_like 'CLI Command'

  describe '#storage_schema' do
    let(:action) { :storage_schema }

    context 'with records that dont need upgrading' do
      before do
        Fabricate(:account)
        Fabricate(:custom_emoji)
        Fabricate(:media_attachment)
        Fabricate(:preview_card)
      end

      it 'does not upgrade storage for the attachments' do
        expect { subject }
          .to output_results('Upgraded storage schema of 0 records')
      end
    end

    context 'with an attachment using a previous storage schema' do
      let(:attachment) { Fabricate(:media_attachment, remote_url: 'https://example.com/file.jpg') }

      before do
        current_path = attachment.file.path
        attachment.update!(file_storage_schema_version: 0)
        FileUtils.mkdir_p(File.dirname(attachment.file.path))
        FileUtils.mv(current_path, attachment.file.path)
      end

      it 'moves the original and persists the new scheme version' do
        previous_path = attachment.file.path

        expect { subject }.to output_results('Upgraded storage schema of 1 records')
        expect(attachment.reload.file.storage_schema_version).to eq(1)
        expect(File).to exist(attachment.file.path)
        expect(File).to_not exist(previous_path)
      end

      context 'with --dry-run' do
        let(:options) { { dry_run: true } }

        it 'does not move or update the attachment' do
          expect { subject }.to output_results('Upgraded storage schema of 1 records (DRY RUN)')
          expect(attachment.reload.file.storage_schema_version).to eq(0)
          expect(File).to exist(attachment.file.path)
        end
      end
    end
  end
end

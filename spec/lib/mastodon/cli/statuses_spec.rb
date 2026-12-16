# frozen_string_literal: true

require 'rails_helper'
require 'mastodon/cli/statuses'

RSpec.describe Mastodon::CLI::Statuses do
  subject { cli.invoke(action, arguments, options) }

  let(:cli) { described_class.new }
  let(:arguments) { [] }
  let(:options) { {} }

  it_behaves_like 'CLI Command'

  describe '#remove', use_transactional_tests: false do
    let(:action) { :remove }

    it 'rejects offline database maintenance before any cleanup in standalone mode' do
      allow(Mastodon::QsqlRuntime).to receive(:ar_free?).and_return(true)
      expect(cli).not_to receive(:remove_statuses)
      expect { subject }.to raise_error(Thor::Error, /QSQL_AR_FREE=0/)
    end

    context 'with small batch size' do
      let(:options) { { batch_size: 0 } }

      it 'exits with error message' do
        expect { subject }
          .to raise_error(Thor::Error, /Cannot run/)
      end
    end

    context 'with an orphan conversation', :clean_committed_records do
      let(:options) { { skip_status_remove: true, skip_media_remove: true, batch_size: 1 } }

      it 'removes selected orphans but keeps conversations referenced by a status', :aggregate_failures do
        orphan = Fabricate(:conversation)
        status = Fabricate(:status)
        keep = status.conversation

        expect { subject }.to output_results('Done after')
        expect(Conversation.find_by(id: orphan.id)).to be_nil
        expect(Conversation.find(keep.id)).to eq(keep)
      end
    end

    context 'with default batch size' do
      it 'removes unreferenced statuses' do
        expect { subject }
          .to output_results('Done after')
      end
    end
  end
end

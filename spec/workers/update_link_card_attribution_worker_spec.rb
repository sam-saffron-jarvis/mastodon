# frozen_string_literal: true

require 'rails_helper'

RSpec.describe UpdateLinkCardAttributionWorker do
  let(:worker) { described_class.new }

  let(:account) { Fabricate(:account, attribution_domains: ['writer.example.com']) }

  describe '#perform' do
    let!(:preview_card) { Fabricate(:preview_card, url: 'https://writer.example.com/article', unverified_author_account: account, author_account: nil) }
    let!(:unattributable_preview_card) { Fabricate(:preview_card, url: 'https://otherwriter.example.com/article', unverified_author_account: account, author_account: nil) }
    let!(:unrelated_preview_card) { Fabricate(:preview_card) }

    it 'resumes after the cursor with only candidate IDs and URLs' do
      later = Fabricate(:preview_card, url: 'https://writer.example.com/later', unverified_author_account: account)
      allow(PreviewCard).to receive(:instantiate).and_call_original
      allow(Account).to receive(:instantiate).and_call_original

      rows, cursor = worker.build_enumerator(account.id, cursor: unattributable_preview_card.id.to_s).next

      expect(cursor).to eq(later.id)
      expect(rows.map { |row| row.to_h.symbolize_keys }).to eq([{ id: later.id, url: later.url }])
      expect(PreviewCard).not_to have_received(:instantiate)
      expect(Account).not_to have_received(:instantiate)
    end

    it 'does not take back a card reassigned after the batch was loaded' do
      other_author = Fabricate(:account)
      rows, = worker.build_enumerator(account.id, cursor: nil).next
      preview_card.update!(unverified_author_account: other_author)

      worker.each_iteration(rows, account.id)

      expect(preview_card.reload).to have_attributes(author_account_id: nil, unverified_author_account_id: other_author.id)
    end

    it 'does not promote cards for an account with no configured domains' do
      account.update_column(:attribution_domains, nil)

      expect { worker.perform(account.id) }.not_to change { preview_card.reload.author_account_id }
    end

    it 'reattributes expected preview cards' do
      expect { worker.perform(account.id) }
        .to change { preview_card.reload.author_account }.from(nil).to(account)
        .and not_change { unattributable_preview_card.reload.author_account }
        .and(not_change { unrelated_preview_card.reload.author_account })
    end
  end
end

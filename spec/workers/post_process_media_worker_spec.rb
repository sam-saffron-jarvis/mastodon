# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PostProcessMediaWorker, :attachment_processing do
  include ActiveSupport::Testing::TimeHelpers

  let(:worker) { described_class.new }

  describe '#perform' do
    let(:media_attachment) { Fabricate(:media_attachment) }

    it 'reprocesses and updates the media attachment' do
      worker.perform(media_attachment.id)

      expect(media_attachment.reload.processing).to eq('complete')
    end

    context 'with committed uploads', :clean_committed_records, use_transactional_tests: false do
      include_context 'with the standalone writer'

      it 'can process an original and edit the stale upload with the production grants' do
        media = media_attachment
        media.update!(processing: :queued)

        with_standalone_writer do
          worker.perform(media.id)
          edited = MediaUploads::Edit.call(media, description: 'New caption', focus: '0.3,-0.4')
          expect(edited).to have_attributes(processing: 'complete', description: 'New caption', focus: '0.3,-0.4')
        end

        expect(media.reload).to have_attributes(processing: 'complete', description: 'New caption', focus: '0.3,-0.4')
      end
    end

    it 'preserves concurrent owner metadata and uses the current post for cache invalidation' do
      media = media_attachment
      status = Fabricate(:status, account: media.account)
      stale = MediaAttachment.find(media.id)
      allow(stale.file).to receive(:reprocess!).with(:original) do
        media.update_column(:description, 'Edited while encoding')
        media.update_column(:status_id, status.id)
        media.update_column(:file_meta, { 'focus' => { 'x' => 0.1, 'y' => -0.2 }, 'small' => { 'width' => 40 } })
        stale.file_meta = { 'original' => { 'width' => 120 } }
      end
      allow(MediaAttachment).to receive(:find).with(media.id).and_return(stale)
      allow(Rails.cache).to receive(:delete).and_call_original

      worker.perform(media.id)

      expect(media.reload).to have_attributes(description: 'Edited while encoding', status_id: status.id, processing: 'complete')
      expect(media.file_meta).to eq('focus' => { 'x' => 0.1, 'y' => -0.2 }, 'small' => { 'width' => 40 }, 'original' => { 'width' => 120 })
      expect(Rails.cache).to have_received(:delete).with("v3:statuses/#{status.id}").once
    end

    it 'persists only the processed original when Paperclip saves before a failed completion', :aggregate_failures do
      media = media_attachment
      current = MediaAttachment.find(media.id)
      status = Fabricate(:status, account: media.account)
      started = Time.current.change(usec: 0)
      allow(media.file).to receive(:reprocess!).with(:original) do
        current.reload.update!(description: 'new caption', blurhash: 'new thumbnail', status_id: status.id, file_meta: { 'focus' => { 'x' => 0.2 } })
        media.file_meta = { 'original' => { 'width' => 99 } }
        travel_to(started + 2.minutes)
        media.save!
      end
      allow(MediaProcessing::Queries::SaveOriginal).to receive(:call).and_call_original
      allow(MediaProcessing::Queries::SaveOriginal).to receive(:call).with(anything, hash_including(processing: MediaAttachment::PROCESSING_STATES.index('complete'))).and_raise('completion interrupted')
      travel_to(started)

      expect { MediaProcessing.transcode!(media) }.to raise_error('completion interrupted')
      expect(current.reload.updated_at).to eq(started + 2.minutes)
      expect(current).to have_attributes(description: 'new caption', blurhash: 'new thumbnail', status_id: status.id, processing: 'in_progress')
      expect(current.file_meta).to eq('focus' => { 'x' => 0.2 }, 'original' => { 'width' => 99 })
    end

    it 'returns true for non-existent record' do
      result = worker.perform(123_123_123)

      expect(result).to be(true)
    end

    context 'when sidekiq retries are exhausted' do
      it 'sets state to failed' do
        described_class.within_sidekiq_retries_exhausted_block({ 'args' => [media_attachment.id] }) do
          worker.perform(media_attachment.id)
        end

        expect(media_attachment.reload.processing).to eq('failed')
      end

      it 'marks failure by ID without loading the attachment' do
        id = media_attachment.id
        allow(MediaAttachment).to receive(:find).and_call_original

        described_class.within_sidekiq_retries_exhausted_block({ 'args' => [id] }) { nil }

        expect(MediaAttachment).not_to have_received(:find)
        expect(media_attachment.reload).to be_processing_failed
      end

      it 'returns true for non-existent record' do
        described_class.within_sidekiq_retries_exhausted_block({ 'args' => [123_123_123] }) do
          expect(worker.perform(123_123_123)).to be(true)
        end
      end
    end
  end
end

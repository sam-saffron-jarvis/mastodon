# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Media' do
  include_context 'with API authentication', oauth_scopes: 'write:media'

  describe 'GET /api/v1/media/:id' do
    subject do
      get "/api/v1/media/#{media.id}", headers: headers
    end

    let(:media) { Fabricate(:media_attachment, account: user.account) }

    it_behaves_like 'forbidden for wrong scope', 'read'

    it 'returns http success with media information' do
      subject

      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')
      expect(response.parsed_body).to match(
        a_hash_including(
          id: media.id.to_s,
          description: media.description,
          type: media.type
        )
      )
    end

    context 'when the media is still being processed' do
      before do
        media.update(processing: :in_progress)
      end

      it 'returns http partial content' do
        subject

        expect(response).to have_http_status(206)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'when the media belongs to somebody else' do
      let(:media) { Fabricate(:media_attachment) }

      it 'returns http not found' do
        subject

        expect(response).to have_http_status(404)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'when media is attached to a status' do
      let(:media) { Fabricate(:media_attachment, account: user.account, status: Fabricate.build(:status)) }

      it 'returns http not found' do
        subject

        expect(response).to have_http_status(404)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end
  end

  describe 'POST /api/v1/media' do
    subject do
      post '/api/v1/media', headers: headers, params: params
    end

    let(:params) { {} }

    shared_examples 'a successful media upload' do |media_type|
      it 'uploads the file successfully and returns correct media content', :aggregate_failures do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        body = response.parsed_body
        attachment = MediaAttachment.find_owned!(user.account_id, body.fetch(:id))
        expect(attachment).to have_attributes(file_file_name: be_present, file_content_type: be_present, file_file_size: be_positive, status_id: nil)
        expect(attachment.file.exists?(:original)).to be true
        expect(body).to include(id: attachment.id.to_s, description: params[:description], type: media_type, url: be_present)
      end
    end

    it_behaves_like 'forbidden for wrong scope', 'read read:media'

    describe 'when paperclip errors occur' do
      let(:params) { { file: fixture_file_upload('attachment.jpg', 'image/jpeg') } }

      context 'when file type cannot be identified' do
        it 'returns http unprocessable entity' do
          allow(MediaAttachment).to receive(:create!).and_raise(Paperclip::Errors::NotIdentifiedByImageMagickError)

          subject

          expect(response).to have_http_status(422)
          expect(response.content_type)
            .to start_with('application/json')
        end
      end

      context 'when there is a generic error' do
        it 'returns http 500' do
          allow(MediaAttachment).to receive(:create!).and_raise(Paperclip::Error)

          subject

          expect(response).to have_http_status(500)
          expect(response.content_type)
            .to start_with('application/json')
        end
      end
    end

    context 'with image/jpeg', :attachment_processing do
      let(:params) { { file: fixture_file_upload('attachment.jpg', 'image/jpeg'), description: 'jpeg image' } }

      it_behaves_like 'a successful media upload', 'image'
    end

    context 'with image/gif', :attachment_processing do
      let(:params) { { file: fixture_file_upload('attachment.gif', 'image/gif') } }

      it_behaves_like 'a successful media upload', 'image'
    end

    context 'with video/webm', :attachment_processing do
      let(:params) { { file: fixture_file_upload('attachment.webm', 'video/webm') } }

      it_behaves_like 'a successful media upload', 'gifv'
    end
  end

  describe 'PUT /api/v1/media/:id' do
    subject do
      put "/api/v1/media/#{media.id}", headers: headers, params: params
    end

    let(:params) { {} }
    let(:media)  { Fabricate(:media_attachment, status: status, account: user.account, description: 'old') }

    it_behaves_like 'forbidden for wrong scope', 'read read:media'

    context 'when the media belongs to somebody else' do
      let(:media)  { Fabricate(:media_attachment, status: nil) }
      let(:params) { { description: 'Lorem ipsum!!!' } }

      it 'returns http not found' do
        subject

        expect(response).to have_http_status(404)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'when the requesting user owns the media' do
      let(:status) { nil }
      let(:params) { { description: 'Lorem ipsum!!!' } }

      it 'updates the description' do
        expect { subject }.to change { media.reload.description }.from('old').to('Lorem ipsum!!!')
      end

      def after_upload_lookup(&change)
        allow(MediaAttachment).to receive(:find_owned!).and_wrap_original do |lookup, *args, **options|
          lookup.call(*args, **options).tap { change.call }
        end
      end

      it 'does not put a finished transcode back in the queue when editing its caption' do
        media.update!(processing: :queued)
        after_upload_lookup do
          media.update!(processing: :complete, file_meta: { 'original' => { 'width' => 640 } }, file_file_size: 1234)
        end

        subject

        expect(response).to have_http_status(200)
        expect(media.reload).to have_attributes(description: params[:description], processing: 'complete', file_file_size: 1234)
        expect(response.parsed_body.dig('meta', 'original', 'width')).to eq(640)
      end

      it 'does not detach a post linked after the ownership check' do
        post = Fabricate(:status, account: user.account)
        after_upload_lookup { media.update_column(:status_id, post.id) }

        subject

        expect(response).to have_http_status(404)
        expect(media.reload).to have_attributes(status_id: post.id, description: 'old')
      end

      context 'with focus coordinates' do
        let(:params) { { focus: '0.25,-0.5' } }

        it 'merges focus into the latest metadata without restoring an earlier caption' do
          after_upload_lookup do
            media.update!(description: 'new', file_meta: { 'original' => { 'width' => 100 } })
          end

          subject

          expect(response).to have_http_status(200)
          expect(media.reload.description).to eq('new')
          expect(media.file_meta).to eq('focus' => { 'x' => 0.25, 'y' => -0.5 }, 'original' => { 'width' => 100 })
        end
      end

      it 'does not write an upload transferred after lookup' do
        recipient = Fabricate(:account)
        after_upload_lookup { media.update_column(:account_id, recipient.id) }

        subject

        expect(response).to have_http_status(404)
        expect(media.reload).to have_attributes(account_id: recipient.id, description: 'old')
      end

      it 'rejects invalid captions before persistence' do
        params[:description] = 'a' * (MediaAttachment::MAX_DESCRIPTION_LENGTH + 1)

        subject

        expect(response).to have_http_status(422)
        expect(media.reload.description).to eq('old')
      end

      it 'clears a caption without losing existing focus or thumbnail data' do
        media.update!(focus: '0.2,-0.8')
        params[:description] = ''

        subject

        expect(response).to have_http_status(200)
        expect(media.reload).to have_attributes(description: '', focus: '0.2,-0.8')
      end

      context 'with a custom thumbnail', :attachment_processing do
        let(:media) { Fabricate(:media_attachment, account: user.account, file: attachment_fixture('boop.ogg'), description: 'old') }
        let(:params) { { thumbnail: fixture_file_upload('attachment.jpg', 'image/jpeg') } }

        it 'stores the new preview, metadata and blurhash while retaining current focus and audio' do
          original = media.file_meta.fetch('original')
          blurhash = media.blurhash
          after_upload_lookup { media.update!(focus: '-0.4,0.3') }

          subject

          expect(response).to have_http_status(200)
          expect(media.reload).to have_attributes(description: 'old', focus: '-0.4,0.3', thumbnail_content_type: 'image/jpeg')
          expect(media.thumbnail.exists?(:original)).to be true
          expect(media.blurhash).to be_present
          expect(media.blurhash).not_to eq(blurhash)
          expect(media.file_meta).to include('original' => original, 'small' => be_present, 'colors' => be_present)
          expect(response.parsed_body.fetch('meta')).to eq(media.file_meta)
        end
      end

      context 'when the media is attached to a status' do
        let(:status) { Fabricate(:status, account: user.account) }

        it 'returns http not found' do
          subject

          expect(response).to have_http_status(404)
          expect(response.content_type)
            .to start_with('application/json')
        end
      end
    end
  end

  describe 'DELETE /api/v1/media/:id' do
    subject do
      delete "/api/v1/media/#{media.id}", headers: headers
    end

    context 'when media is not attached to a status' do
      let(:media) { Fabricate(:media_attachment, account: user.account, status: nil) }

      it 'checks ownership and usage in the delete itself' do
        media
        events = capture_notifications('sql.qsql') { subject }
        labels = events.map { |event| event.payload[:label] }.grep(/Media(?:Attachment|Uploads)/)

        expect(response).to have_http_status(200)
        expect(labels).to eq(['MediaUploads::Queries::RemoveUnposted'])
      end

      it 'returns http empty response' do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')

        expect(MediaAttachment.find_by(id: media.id)).to be_nil
      end
    end

    context 'when media is attached to a status' do
      let(:media) { Fabricate(:media_attachment, account: user.account, status: Fabricate.build(:status)) }

      it 'returns http unprocessable entity' do
        subject

        expect(response).to have_http_status(422)
        expect(response.content_type)
          .to start_with('application/json')
        expect(response.parsed_body).to match(
          a_hash_including(
            error: 'Media attachment is currently used by a status'
          )
        )

        expect(MediaAttachment.find_by(id: media.id)).to be_present
      end
    end

    context 'when the media belongs to somebody else' do
      let(:media) { Fabricate(:media_attachment, status: nil) }

      it 'returns http not found' do
        subject

        expect(response).to have_http_status(404)
        expect(response.content_type)
          .to start_with('application/json')

        expect(MediaAttachment.find_by(id: media.id)).to be_present
      end
    end
  end
end

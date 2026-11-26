#!/usr/bin/env python3
"""Export an uncut demo and an optional 8x edit, preserving every message boundary."""
import argparse
import datetime
import json
import pathlib
import statistics
import subprocess


def merge(spans):
    result = []
    for start, end in sorted(spans):
        if end <= start:
            continue
        if result and start <= result[-1][1]:
            result[-1][1] = max(end, result[-1][1])
        else:
            result.append([start, end])
    return result


def make_segments(timeline, speed=8, handles=2):
    duration = timeline['source_duration_seconds']
    protected = merge([(max(0, e['source_video_seconds']-handles),
                        min(duration, e['source_video_seconds']+handles))
                       for e in timeline['events'] if e['event'] not in
                       {'clock_sync', 'recording_session_ready'}])
    candidates = []
    for message in timeline['messages']:
        if message['role'] != 'assistant' or 'end_seconds' not in message:
            continue
        start, end = message['start_seconds'], message['end_seconds']
        first = message.get('first_streamed_text_seconds', end)
        if first-start > 12:
            candidates.append((start, first))  # Long prompt/image processing.
        if any(name in {'bash', 'preview_js'} for name in message.get('tool_names', [])):
            candidates.append((first, end))  # Code, not final prose or browser actions.
    fast = []
    for start, end in merge(candidates):
        remaining = [(max(0, start), min(end, duration))]
        for low, high in protected:
            pieces = []
            for a, b in remaining:
                if high <= a or low >= b:
                    pieces.append((a, b))
                else:
                    pieces.extend([(a, min(b, low)), (max(a, high), b)])
            remaining = [(a, b) for a, b in pieces if b > a]
        fast.extend((a, b) for a, b in remaining if b-a >= 10)
    segments, cursor, elapsed = [], 0, 0
    for a, b in merge(fast) + [[duration, duration]]:
        for start, end, rate in [(cursor, a, 1), (a, b, speed)]:
            if end <= start:
                continue
            output_end = elapsed+(end-start)/rate
            segments.append(dict(source_start_seconds=start, source_end_seconds=end,
                                 speed=rate, edited_start_seconds=elapsed,
                                 edited_end_seconds=output_end))
            elapsed = output_end
        cursor = b
    # A boundary and its recommended handles must never fall in an accelerated span.
    for segment in segments:
        if segment['speed'] == 1:
            continue
        assert all(segment['source_end_seconds'] <= a or segment['source_start_seconds'] >= b
                   for a, b in protected)
    return segments


def mapped_time(seconds, segments):
    if seconds < 0:
        return seconds
    for segment in segments:
        if seconds <= segment['source_end_seconds']:
            return segment['edited_start_seconds'] + (seconds-segment['source_start_seconds'])/segment['speed']
    return segments[-1]['edited_end_seconds']


def timecode(seconds):
    sign = '-' if seconds < 0 else ''
    milliseconds = round(abs(seconds)*1000)
    hours, milliseconds = divmod(milliseconds, 3_600_000)
    minutes, milliseconds = divmod(milliseconds, 60_000)
    whole, milliseconds = divmod(milliseconds, 1000)
    return f'{sign}{hours:02}:{minutes:02}:{whole:02}.{milliseconds:03}'


def refine_vision_marker(root, timeline, ffmpeg):
    """Correct an empty vision-progress callback using the captured reply pixels.

    Needed only for the first instrumented take; newer app builds ignore empty
    callbacks when recording the first streamed-text marker.
    """
    observation_path = root/'vision-first-text-observation.json'
    if not observation_path.exists():
        return
    observation = json.loads(observation_path.read_text())
    message = timeline['messages'][-1]
    if message['role'] != 'assistant' or message.get('first_streamed_text_seconds', 1e9)-message['start_seconds'] > 0.1:
        return
    # Convert before cropping so JPEG 4:4:4 and video 4:2:0 have the same
    # exact 395-pixel width, rather than chroma-rounded, misaligned frames.
    crop = 'format=gray,crop=395:30:22:940'
    common = [ffmpeg, '-nostdin', '-v', 'error']
    baseline = subprocess.check_output(common+['-i', str(root/'vision-waiting.jpg'),
        '-vf', crop, '-frames:v', '1', '-f', 'rawvideo', '-pix_fmt', 'gray', '-'])
    begin = max(0, observation['previous_source_seconds']-.25)
    end = observation['changed_source_seconds']+.25
    raw = subprocess.check_output(common+['-ss', str(begin), '-i', str(root/'BonsaiPad-TicTacToe-Source.mp4'),
        '-t', str(end-begin), '-vf', crop+',fps=30', '-f', 'rawvideo', '-pix_fmt', 'gray', '-'])
    size = len(baseline)
    scores = [sum(abs(a-b) for a, b in zip(baseline, raw[offset:offset+size]))/size
              for offset in range(0, len(raw)-size+1, size)]
    quiet = statistics.median(scores[:5])
    threshold = quiet+max(0.8, (max(scores)-quiet)*0.25)
    first = next(i for i in range(5, len(scores)-1) if scores[i]>threshold and scores[i+1]>threshold)
    seconds = begin+first/30
    assert message['start_seconds'] < seconds < message['end_seconds']
    for event in timeline['events']:
        event['native_sequence'] = event['sequence']
        if event['event'] == 'message_first_streamed_text' and event.get('message_index') == message['message_index']:
            event['event'] = 'vision_progress_started'
            event['note'] = 'Empty vision-runtime update, not visible assistant text.'
    timeline['events'].append(dict(event='message_first_streamed_text',
        message_index=message['message_index'], role='assistant', source_video_seconds=seconds,
        timestamp_source='Captured-video reply-region change from Working… to first text',
        approximate_uncertainty_seconds=0.1))
    timeline['events'].sort(key=lambda event: event['source_video_seconds'])
    for index, event in enumerate(timeline['events']):
        event['sequence'] = index+1
    message['first_streamed_text_seconds'] = seconds
    message['first_streamed_text_timestamp_source'] = 'Captured-video frame inspection; see vision-marker-refinement.json'
    detail = dict(message_index=message['message_index'], source_seconds=seconds,
                  inspected_start_seconds=begin, inspected_end_seconds=end,
                  threshold=threshold, crop=crop, mean_pixel_difference_by_frame=scores,
                  note='Native vision-progress update was empty. First visible reply marker is recovered from the actual unmodified video, within approximately 0.1 seconds.')
    (root/'vision-marker-refinement.json').write_text(json.dumps(detail, indent=2)+'\n')
    timeline['vision_first_text_refinement'] = {key: detail[key] for key in
        ('message_index', 'source_seconds', 'note')}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('directory', type=pathlib.Path)
    parser.add_argument('--ffmpeg', default='/opt/homebrew/opt/ffmpeg-full/bin/ffmpeg'
                        if pathlib.Path('/opt/homebrew/opt/ffmpeg-full/bin/ffmpeg').exists() else 'ffmpeg')
    parser.add_argument('--edit-only', action='store_true', help='Reuse an existing full-speed export.')
    args = parser.parse_args()
    root = args.directory.resolve()
    path = root/'BonsaiPad-TicTacToe-Demo.timestamps.json'
    timeline = json.loads(path.read_text())
    source = root/'BonsaiPad-TicTacToe-Source.mp4'
    full, edited = root/'BonsaiPad-TicTacToe-Full.mp4', root/'BonsaiPad-TicTacToe-Demo.mp4'
    if edited.exists() or (full.exists() and not args.edit_only):
        raise SystemExit('Refusing to replace an existing export')
    if args.edit_only and not full.exists():
        raise SystemExit('--edit-only requires the existing full-speed export')
    refine_vision_marker(root, timeline, args.ffmpeg)
    segments = make_segments(timeline)
    expressions = []
    fast = []
    for segment in segments:
        start, end, rate = (segment[k] for k in ('source_start_seconds', 'source_end_seconds', 'speed'))
        expressions.append(f'max(0,min(T-{start:.6f},{end-start:.6f}))/{rate}')
        if rate > 1:
            fast.append(f'between(t,{start:.6f},{end:.6f})')
    font = '/System/Library/Fonts/Supplemental/Arial.ttf'
    base = 'fps=30,scale=1600:1200:flags=lanczos,setsar=1'
    # Draw source-clock text before changing PTS, so the elapsed clock advances 8x
    # during the timelapse and remains tied to the uncut video and JSON markers.
    filters = base + f",drawtext=fontfile={font}:text='Elapsed %{{pts\\:hms}}':fontcolor=white:fontsize=22:box=1:boxcolor=black@0.75:boxborderw=7:x=(w-tw)/2:y=12"
    if fast:
        filters += f",drawtext=fontfile={font}:text='8x timelapse':fontcolor=white:fontsize=20:box=1:boxcolor=black@0.75:boxborderw=6:x=(w-tw)/2:y=43:enable='" + '+'.join(fast) + "'"
    filters += ",setpts='(" + '+'.join(expressions) + ")/TB',fps=30"
    (root/'viewing-filter.txt').write_text(filters)
    common = [args.ffmpeg, '-nostdin', '-hide_banner', '-n', '-i', str(source), '-an',
              '-c:v', 'libx264', '-preset', 'fast', '-crf', '18', '-pix_fmt', 'yuv420p', '-movflags', '+faststart']
    jobs = []
    exports = [('viewing-export.log', edited, filters)]
    if not args.edit_only:
        exports.insert(0, ('full-export.log', full, base))
    for name, output, graph in exports:
        log = (root/name).open('w')
        jobs.append((subprocess.Popen(common+['-vf', graph, str(output)], stdout=log, stderr=log), log))
    for process, log in jobs:
        status = process.wait()
        log.close()
        if status:
            raise RuntimeError('Export failed; see export logs')
    timeline['original_capture'] = source.name
    timeline['source_video'] = full.name
    timeline['edited_video'] = edited.name
    timeline['edited_duration_seconds'] = segments[-1]['edited_end_seconds']
    timeline['export_frame_rate'] = 30
    clock = json.loads((root/'capture-clock.json').read_text())
    timeline['recording_started_utc'] = datetime.datetime.fromtimestamp(
        clock['first_frame_unix_seconds'], datetime.timezone.utc).isoformat()
    timeline['recording_clock'] = {key: clock[key] for key in
        ('first_frame_host_seconds', 'first_frame_unix_seconds', 'last_frame_video_seconds', 'frames', 'clock')}
    timeline['clock_sync']['samples'] = json.loads((root/'clock-sync.json').read_text())
    timeline['edit_segments'] = segments
    timeline['editing']['timestamp_overlay'] = 'Elapsed uncut source time, rendered before speed changes. Accelerated sections also say 8x timelapse.'
    for event in timeline['events']:
        event['edited_video_seconds'] = round(mapped_time(event['source_video_seconds'], segments), 6)
        event['source_timecode'] = timecode(event['source_video_seconds'])
        event['edited_timecode'] = timecode(event['edited_video_seconds'])
        event['full_video_frame_30fps'] = round(event['source_video_seconds']*30)
    for message in timeline['messages']:
        for key in ('start_seconds', 'end_seconds', 'first_streamed_text_seconds', 'interrupted_seconds'):
            if key in message:
                message['edited_'+key] = round(mapped_time(message[key], segments), 6)
                message[key.replace('_seconds', '_timecode')] = timecode(message[key])
                message[key.replace('_seconds', '_frame_30fps')] = round(message[key]*30)
                message['edited_'+key.replace('_seconds', '_timecode')] = timecode(message['edited_'+key])
    for milestone in timeline['milestones']:
        milestone['edited_video_seconds'] = round(mapped_time(milestone['source_video_seconds'], segments), 6)
        milestone['source_timecode'] = timecode(milestone['source_video_seconds'])
    messages = {message['message_index']: message for message in timeline['messages']}
    tools = []
    active = None
    for event in timeline['events']:
        if event['event'] == 'tool_started':
            active = dict(tool_name=event['tool_name'], assistant_message_index=event['assistant_message_index'],
                          arguments=event['arguments'], start_seconds=event['source_video_seconds'],
                          edited_start_seconds=event['edited_video_seconds'], start_timecode=event['source_timecode'])
            tools.append(active)
        elif event['event'] == 'tool_completed' and active:
            active.update(end_seconds=event['source_video_seconds'], edited_end_seconds=event['edited_video_seconds'],
                          end_timecode=event['source_timecode'])
        elif event['event'] == 'message_started' and event.get('role') == 'tool' and active:
            active['result_message_index'] = event['message_index']
            messages[event['message_index']]['tool_name'] = active['tool_name']
            messages[event['message_index']]['assistant_message_index'] = active['assistant_message_index']
            active = None
    timeline['tool_executions'] = tools
    path.write_text(json.dumps(timeline, indent=2, ensure_ascii=False)+'\n')
    print(json.dumps({'source_seconds': timeline['source_duration_seconds'],
                      'edited_seconds': timeline['edited_duration_seconds'], 'segments': len(segments)}))


if __name__ == '__main__':
    main()

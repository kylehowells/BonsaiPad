#!/usr/bin/env python3
"""Make a ~30s continuous timelapse with every message boundary and real-time play."""
import argparse
import hashlib
import json
import pathlib
import subprocess


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('timeline', type=pathlib.Path)
    parser.add_argument('--output-dir', type=pathlib.Path, required=True)
    parser.add_argument('--target-seconds', type=float, default=30)
    parser.add_argument('--ffmpeg', default='/opt/homebrew/opt/ffmpeg-full/bin/ffmpeg')
    args = parser.parse_args()
    timeline = json.loads(args.timeline.read_text())
    source = args.timeline.parent / timeline['source_video']
    root = args.output_dir.resolve()
    root.mkdir(parents=True, exist_ok=True)
    output = root/'BonsaiPad-TicTacToe-Social-30s.mp4'
    if output.exists():
        raise SystemExit('Refusing to overwrite an existing social export')
    duration = timeline['source_duration_seconds']
    complete = next(e['source_video_seconds'] for e in timeline['events'] if e['event']=='agent_finished')
    loaded = next(e['source_video_seconds'] for e in timeline['events'] if e['event']=='model_loaded')

    # Real-time spans show first text, page/snapshot reveals, the complete play
    # sequence, and the result. Shorter transitions still include every boundary.
    normal = [(0,.5,'Opening'), (loaded-.5,loaded+.8,'Model loaded'),
              (complete-.6,complete+1.5,'Final result'),
              (duration-1,duration,'Full elapsed-time ending')]
    for message in timeline['messages']:
        if message['role']=='assistant' and 'first_streamed_text_seconds' in message:
            first = message['first_streamed_text_seconds']
            normal.append((first-.35,first+.4,f"Message {message['message_index']} first text"))
    for tool in timeline['tool_executions']:
        start, end = tool['start_seconds'],tool['end_seconds']
        if tool['tool_name']=='preview_js': normal.append((start-.25,end+.45,'Game play and tests'))
        if tool['tool_name']=='preview': normal.append((end-.1,end+.75,'Preview reveal'))
        if tool['tool_name']=='browser_logs': normal.append((end,end+.75,'Console result'))
        if tool['tool_name']=='preview_snapshot': normal.append((end,end+1,'Snapshot reveal'))
    boundaries = [(event['source_video_seconds']-.5,event['source_video_seconds']+.65,
                   event['event']) for event in timeline['events']
                  if event['event'] in {'message_started','message_completed','model_load_started','model_loaded'}]
    points = sorted({0,duration} | {max(0,min(duration,t)) for a,b,_ in normal+boundaries for t in (a,b)})
    spans = []
    source_by_rate = {1:0,3:0,'fast':0}
    for start,end in zip(points,points[1:]):
        mid = (start+end)/2
        labels = [label for a,b,label in normal if a<=mid<=b]
        rate = 1 if labels else 3 if any(a<=mid<=b for a,b,_ in boundaries) else 'fast'
        source_by_rate[rate] += end-start
        spans.append(dict(source_start_seconds=start,source_end_seconds=end,
                          speed=rate,reason='; '.join(labels) if labels else
                          'Message boundary transition' if rate==3 else 'Generation / waiting timelapse'))
    fixed = source_by_rate[1]+source_by_rate[3]/3
    if fixed>=args.target_seconds:
        raise SystemExit('Protected intervals already exceed target duration')
    fast_rate = min(range(8,513,8),key=lambda rate:abs(fixed+source_by_rate['fast']/rate-args.target_seconds))
    segments = []
    elapsed = 0
    for span in spans:
        if span['speed']=='fast': span['speed']=fast_rate
        if segments and segments[-1]['speed']==span['speed']:
            segments[-1]['source_end_seconds']=span['source_end_seconds']
            segments[-1]['reasons'].add(span['reason'])
        else:
            segments.append(dict(source_start_seconds=span['source_start_seconds'],
                source_end_seconds=span['source_end_seconds'],speed=span['speed'],reasons={span['reason']}))
    for segment in segments:
        segment['reasons']=sorted(segment['reasons'])
        segment['output_start_seconds']=elapsed
        elapsed += (segment['source_end_seconds']-segment['source_start_seconds'])/segment['speed']
        segment['output_end_seconds']=elapsed

    def mapped(seconds):
        if seconds<0:return seconds
        for segment in segments:
            if seconds<=segment['source_end_seconds']:
                return segment['output_start_seconds']+(seconds-segment['source_start_seconds'])/segment['speed']
        return elapsed

    # Confirm no play time is accelerated and no message edge is rushed at the
    # bulk timelapse rate. All source time is retained, including the final hold.
    for tool in timeline['tool_executions']:
        if tool['tool_name']=='preview_js':
            assert all(s['speed']==1 for s in segments if s['source_start_seconds']<tool['end_seconds'] and s['source_end_seconds']>tool['start_seconds'])
    for message in timeline['messages']:
        for key in ('start_seconds','end_seconds'):
            t=message[key]
            assert all(s['speed'] in (1,3) for s in segments if s['source_start_seconds']<t+.64 and s['source_end_seconds']>t-.49)
    assert abs(segments[-1]['source_end_seconds']-duration)<1e-6
    assert all(abs(a['source_end_seconds']-b['source_start_seconds'])<1e-6 for a,b in zip(segments,segments[1:]))

    font='/System/Library/Fonts/Supplemental/Arial Bold.ttf'
    filters='fps=30,scale=1600:1200:flags=lanczos,setsar=1'
    # Stamp the original source PTS before retiming, so the counter always
    # measures the actual recorded elapsed time, not the 30s playback clock.
    filters+=f",drawtext=fontfile='{font}':text='Elapsed %{{pts\\:hms}}':fontcolor=white:fontsize=30:box=1:boxcolor=black@0.8:boxborderw=12:x=w-tw-28:y=h-th-75"
    for rate,label in [(1,'REAL TIME 1x'),(3,'3x'),(fast_rate,f'{fast_rate}x TIMELAPSE')]:
        enable='+'.join(f'(gte(t,{s["source_start_seconds"]:.9f})*lt(t,{s["source_end_seconds"]:.9f}))' for s in segments if s['speed']==rate)
        if enable:
            filters+=f",drawtext=fontfile='{font}':text='{label}':fontcolor=white:fontsize=26:box=1:boxcolor=black@0.8:boxborderw=10:x=w-tw-28:y=h-th-28:enable='{enable}'"
    terms=[f'max(0,min(T-{s["source_start_seconds"]:.9f},{s["source_end_seconds"]-s["source_start_seconds"]:.9f}))/{s["speed"]}' for s in segments]
    filters+=",setpts='("+'+'.join(terms)+")/TB',fps=30"
    (root/'social-filter.txt').write_text(filters)
    plan=dict(schema_version=1,source_video=str(source.resolve()),source_duration_seconds=duration,
        video=output.name,target_duration_seconds=args.target_seconds,planned_duration_seconds=elapsed,
        generation_speed=fast_rate,boundary_speed=3,gameplay_speed=1,
        clock_overlay='Bottom right: original elapsed recording time, drawn before retiming; speed label always visible.',
        continuous_source=True,segments=segments,messages=[],tools=[],events=[])
    for message in timeline['messages']:
        item={key:message[key] for key in ('message_index','role','tool_name','tool_names') if key in message}
        for key in ('start_seconds','end_seconds','first_streamed_text_seconds'):
            if key in message:
                item['source_'+key]=message[key];item['output_'+key]=mapped(message[key])
        plan['messages'].append(item)
    for tool in timeline['tool_executions']:
        plan['tools'].append(dict(tool_name=tool['tool_name'],source_start_seconds=tool['start_seconds'],
            source_end_seconds=tool['end_seconds'],output_start_seconds=mapped(tool['start_seconds']),
            output_end_seconds=mapped(tool['end_seconds'])))
    for event in timeline['events']:
        if event['event'] in {'clock_sync','recording_session_ready','vision_progress_started'}:continue
        plan['events'].append(dict(event=event['event'],message_index=event.get('message_index'),
            tool_name=event.get('tool_name'),source_seconds=event['source_video_seconds'],
            output_seconds=mapped(event['source_video_seconds'])))
    sidecar=root/'BonsaiPad-TicTacToe-Social-30s.timestamps.json'
    sidecar.write_text(json.dumps(plan,indent=2)+'\n')
    command=[args.ffmpeg,'-nostdin','-hide_banner','-n','-i',str(source),'-an','-vf',filters,
             '-c:v','libx264','-preset','fast','-crf','18','-pix_fmt','yuv420p','-movflags','+faststart',str(output)]
    print(json.dumps({'planned_seconds':elapsed,'bulk_speed':fast_rate,'segments':len(segments)}),flush=True)
    with (root/'export.log').open('w') as log:
        subprocess.run(command,stdout=log,stderr=log,check=True)
    probe=json.loads(subprocess.check_output(['ffprobe','-v','error','-show_format','-show_streams','-of','json',str(output)]))
    plan['duration_seconds']=float(probe['format']['duration'])
    plan['sha256']=hashlib.file_digest(output.open('rb'),'sha256').hexdigest()
    assert abs(plan['duration_seconds']-args.target_seconds)<1
    sidecar.write_text(json.dumps(plan,indent=2)+'\n')
    print(json.dumps({'exported':str(output),'seconds':plan['duration_seconds'],'sha256':plan['sha256']}),flush=True)


if __name__=='__main__':main()

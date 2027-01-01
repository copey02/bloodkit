  let rate=1;
  // Rebase once in AudioContext seconds using the outgoing rate. A speed
  // change during the scheduled lead-in must preserve that start time.
  function changeRate(next){
    if(rate===next)return;
    if(running){
      const at=Math.max(started,context.currentTime);
      head+=(at-started)*rate;
      started=at;
      for(const {node} of players)node.playbackRate.setValueAtTime(next,at);
    }
    rate=next;
  }

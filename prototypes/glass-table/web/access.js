// Stable nodes keep assistive focus on the same record through a re-sort.
// A visual card exposes one spanning data cell with all column names/values.
function cairnAccess(node){
  const group=(role,parent,label)=>{
    const el=document.createElement("div");
    el.setAttribute("role",role);
    if(label)el.setAttribute("aria-label",label);
    parent.append(el);
    return el;
  };
  const filters=group("group",node,"Filters"),actions=group("group",node,"Table options");
  const grid=group("grid",node),head=group("row",grid),batch=group("group",node,"Selection");
  grid.setAttribute("aria-multiselectable","true");
  head.setAttribute("aria-rowindex",1);
  const rows=new Map(),buttons=new Map();
  function aria(el,name,value){
    const key="aria-"+name;
    if(value==null){if(el.hasAttribute(key))el.removeAttribute(key)}
    else if(el.getAttribute(key)!==String(value))el.setAttribute(key,value);
  }
  function place(parent,item,before){
    if(item===before)return;
    if(parent.moveBefore)parent.moveBefore(item,before);
    else parent.insertBefore(item,before);
  }
  function update(f,view){
    const live=new Set(),rowKeys=new Set();
    const selected=f.targets.find(t=>t.id==="row:"+f.cursor)||f.targets.find(t=>t.role==="row");
    const sortable=f.targets.filter(t=>t.role==="column").length;
    aria(grid,"rowcount",f.total+1);aria(grid,"colcount",sortable+2);aria(grid,"label",f.title);
    let before=head.nextElementSibling;
    const nextCells=new Map();
    for(const t of f.targets){
      const {id,role,box,label,index}=t;
      const column=role==="column";
      const filter=role==="filter";
      const check=role==="check";
      const row=role==="row";
      const part=index>0?id.slice(id.indexOf(":")+1):null;
      let parent=filter?filters:column||id==="all"?head:
        ["copy","save","undo","clear"].includes(id)?batch:actions;
      if(part!==null){
        parent=rows.get(part);
        if(!parent){
          parent=group("row",grid);
          rows.set(part,parent);
        }
        if(!rowKeys.has(part)){
          place(grid,parent,before);
          before=parent.nextElementSibling;
        }
        aria(parent,"rowindex",index+1);
        if(row||check)aria(parent,"selected",t.selected);
        rowKeys.add(part);
      }
      live.add(id);
      let item=buttons.get(id);
      if(!item){
        const cell=(index||parent===head)?group(parent===head?"columnheader":"gridcell",parent):null;
        const button=document.createElement("button");
        button.type="button";button.dataset.id=id;
        (cell||parent).append(button);
        if(check)button.setAttribute("role","checkbox");
        item={cell,button};buttons.set(id,item);
      }
      const {button,cell}=item;
      if(cell){
        // The select-all cell and clipped side buttons may reappear.
        const next=nextCells.has(parent)?nextCells.get(parent):parent.firstElementChild;
        place(parent,cell,next);
        nextCells.set(parent,cell.nextElementSibling);
        if(column)aria(cell,"sort",t.sort);
        if(row)aria(cell,"colspan",sortable);
        const col=column?Number(id.slice(5))+2:check?1:row?2:sortable+2;
        aria(cell,"colindex",col);
      }
      aria(button,"label",label);
      if(check)aria(button,"checked",t.mixed?"mixed":t.selected);
      if(filter||role==="toggle"||row)aria(button,"pressed",t.selected);
      button.tabIndex=filter&&!t.selected||index&&index!==selected?.index?-1:0;
      // Metrics across the entire card are part of the row. Its two
      // accessory buttons sit above it, with their own focus targets.
      const b=sidebarBox(row?{...box,x:t.bounds.x,w:t.bounds.w}:box,view);
      button.style.zIndex=index&&!row?"1":"";
      Object.assign(button.style,{left:b.x+"px",top:b.y+"px",width:b.w+"px",height:b.h+"px"});
    }
    for(const [id,{button,cell}] of buttons){
      if(!live.has(id)){(cell||button).remove();buttons.delete(id)}
    }
    for(const [id,row] of rows)if(!rowKeys.has(id)){row.remove();rows.delete(id)}
    filters.hidden=!filters.childElementCount;
    batch.hidden=!batch.childElementCount;
  }
  return {update,get:id=>buttons.get(id)?.button};
}

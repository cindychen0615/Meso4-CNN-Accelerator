`timescale 1ns / 1ps
// Independent six-layer mathematical reference, CHW layout.
// Checks all six layer streams, every inter-layer write, FC1 postprocessing, final RAM,
// MAC counts, start/done pulses, and configuration lockout.
module tb_meso4_top;
    localparam integer SHIFT1=4, SHIFT2=4, SHIFT3=4, SHIFT4=4, SHIFT_FC1=4;
    reg clk=0;
    always #5 clk=~clk;
    reg rst_n=1, start=0, cfg_we=0;
    reg [2:0] cfg_layer=0;
    reg [2:0] cfg_bank=0;
    reg [15:0] cfg_addr=0;
    reg signed [31:0] cfg_wdata=0;
    reg rd_addr=0;
    wire cfg_ready, busy, done, out_valid;
    wire signed [31:0] rd_data, out_data;
    wire out_neuron, predicted_class, class_valid;
    meso4_top #(.CONV1_SHIFT(SHIFT1), .CONV2_SHIFT(SHIFT2), .CONV3_SHIFT(SHIFT3), .CONV4_SHIFT(SHIFT4), .FC1_SHIFT(SHIFT_FC1)) dut (
        .clk(clk), .rst_n(rst_n), .start(start),
        .cfg_we(cfg_we), .cfg_layer(cfg_layer), .cfg_bank(cfg_bank),
        .cfg_addr(cfg_addr), .cfg_wdata(cfg_wdata), .cfg_ready(cfg_ready),
        .rd_addr(rd_addr), .rd_data(rd_data), .busy(busy), .done(done),
        .out_valid(out_valid), .out_neuron(out_neuron), .out_data(out_data),
        .predicted_class(predicted_class), .class_valid(class_valid)
    );

    reg signed [7:0] ref1 [0:32767];
    reg signed [7:0] ref2 [0:8191];
    integer errors=0, n1=0, copies=0, n2=0, reads=0;
    integer starts1=0, starts2=0, dones=0;
    integer sum1=0, sum2=0, sum3=0;
    reg signed [7:0] ref3 [0:4095];
    integer n3=0, copies23=0, starts3=0, zeros3=0, max3=0;
    integer busy_cfg_attempts=0;
    reg signed [7:0] ref4 [0:255];
    integer n4=0, copies34=0, starts4=0, sum4=0, zeros4=0, max4=0;
    integer dones123=0, dones1234=0;
    reg signed [7:0] ref_fc1 [0:15];
    reg signed [31:0] ref_raw_fc1 [0:15];
    integer nfc1=0, rawfc1=0, relufc1=0, quantfc1=0, copies4fc1=0;
    integer startsfc1=0, zerosfc1=0, maxfc1=0, clippedfc1=0, fc1_mac_cycles=0;
    integer fc1_weight_writes=0, fc1_bias_writes=0;


    reg signed [31:0] ref_logit [0:1];
    reg ref_class;
    integer copies12fc=0, nfc2=0, rawfc2=0, startsfc2=0, dones5=0;
    integer fc2_weight_writes=0, fc2_bias_writes=0;
    integer fc2_mem_reads=0, fc2_mac_cycles=0, fc2_clear_cycles=0;
    integer class_pulses=0, child_class_pulses=0, child_dones=0;
    integer start_fc2_cycle=0, cycles=0;

    function automatic integer wfc2;
        input integer neuron, feature;
        begin wfc2=(17*neuron+9*feature+3)%63-31; end
    endfunction
    function automatic integer bfc2;
        input integer neuron;
        begin bfc2=(neuron==0)?-100:37; end
    endfunction
    function automatic integer raw_fc2;
        input integer neuron;
        integer i,a;
        begin
            raw_fc2=bfc2(neuron);
            for(i=0;i<16;i=i+1) begin
                a=$signed(ref_fc1[i]);
                raw_fc2=raw_fc2+a*wfc2(neuron,i);
            end
        end
    endfunction

    function automatic integer image_value;
        input integer c,y,x;
        begin image_value=(c*11+y*3+x*7+(x*y)%23)%47-23; end
    endfunction
    function automatic integer w1;
        input integer f,c,r,k;
        begin w1=(f*5+c*7+r*3+k*2+f*c)%11-5; end
    endfunction
    function automatic integer w2;
        input integer f,c,r,k;
        begin w2=(f*13+c*7+r*3+k*5+f*c)%17-8; end
    endfunction
    function automatic integer b1;
        input integer f;
        begin b1=f*19-60; end
    endfunction
    function automatic integer b2;
        input integer f;
        begin b2=f*37-91; end
    endfunction
    function automatic integer w3;
        input integer f,c,r,k;
        begin w3=(f*13+c*7+r*3+k*5+f*c)%17-8; end
    endfunction
    function automatic integer b3;
        input integer f;
        begin b3=37*f-91; end
    endfunction
    function automatic integer gain3;
        input integer f;
        begin
            case(f%8)
                0: gain3=256; 1: gain3=384;
                2: gain3=-256; 3: gain3=128;
                4: gain3=512; 5: gain3=768;
                6: gain3=-384; default: gain3=1024;
            endcase
            if(f>=8) begin
                if(gain3<0) gain3=gain3-64;
                else gain3=gain3+64;
            end
        end
    endfunction
    function automatic integer offset3;
        input integer f;
        begin
            case(f%8)
                0: offset3=-128; 1: offset3=91;
                2: offset3=-257; 3: offset3=25600;
                4: offset3=-64000; 5: offset3=128;
                6: offset3=51200; default: offset3=0;
            endcase
            if(f>=8) offset3=offset3+128*f;
        end
    endfunction
    function automatic integer gain;
        input integer layer,f;
        begin
            if (layer==0) begin
                case(f)
                    0:gain=256; 1:gain=384; 2:gain=-256; 3:gain=128;
                    4:gain=512; 5:gain=768; 6:gain=-384; default:gain=1024;
                endcase
            end else if (layer==1) begin
                case(f)
                    0:gain=128; 1:gain=256; 2:gain=-256; 3:gain=384;
                    4:gain=512; 5:gain=128; 6:gain=-384; default:gain=768;
                endcase
            end else gain=gain3(f);
        end
    endfunction
    function automatic integer offset;
        input integer layer,f;
        begin
            if(layer==0) offset=(f*32+20)*256;
            else if(layer==1) offset=(f*45-30)*256;
            else offset=offset3(f);
        end
    endfunction
    function automatic integer bn_relu;
        input integer v,g,o;
        reg signed [63:0] z;
        begin
            z=v; z=z*g+o;
            // Negative results map to zero after ReLU; positive uses floor /256.
            if(z<=0) bn_relu=0;
            else if(z/256>64'sd2147483647) bn_relu=32'sh7fffffff;
            else bn_relu=z/256;
        end
    endfunction
    function automatic integer raw1;
        input integer f,y,x;
        integer c,r,k,sy,sx;
        begin
            raw1=b1(f);
            for(c=0;c<3;c=c+1)
                for(r=0;r<3;r=r+1)
                    for(k=0;k<3;k=k+1) begin
                        sy=y+r-1; sx=x+k-1;
                        if(sy>=0 && sy<128 && sx>=0 && sx<128)
                            raw1=raw1+image_value(c,sy,sx)*w1(f,c,r,k);
                    end
        end
    endfunction
    function automatic integer raw2;
        input integer f,y,x;
        integer c,r,k,sy,sx,a;
        begin
            raw2=b2(f);
            for(c=0;c<8;c=c+1)
                for(r=0;r<5;r=r+1)
                    for(k=0;k<5;k=k+1) begin
                        sy=y+r-2; sx=x+k-2;
                        if(sy>=0 && sy<64 && sx>=0 && sx<64) begin
                            a=$signed(ref1[c*4096+sy*64+sx]);
                            raw2=raw2+a*w2(f,c,r,k);
                        end
                    end
        end
    endfunction
    function automatic integer raw3;
        input integer f,y,x;
        integer c,r,k,sy,sx,a;
        begin
            raw3=b3(f);
            for(c=0;c<8;c=c+1)
                for(r=0;r<5;r=r+1)
                    for(k=0;k<5;k=k+1) begin
                        sy=y+r-2; sx=x+k-2;
                        if(sy>=0 && sy<32 && sx>=0 && sx<32) begin
                            a=$signed(ref2[c*1024+sy*32+sx]);
                            raw3=raw3+a*w3(f,c,r,k);
                        end
                    end
        end
    endfunction
    function automatic integer golden_pool;
        input integer layer,f,y,x;
        integer dy,dx,v,m,s;
        begin
            m=0;
            for(dy=0;dy<2;dy=dy+1)
                for(dx=0;dx<2;dx=dx+1) begin
                    if(layer==0) v=raw1(f,2*y+dy,2*x+dx);
                    else if(layer==1) v=raw2(f,2*y+dy,2*x+dx);
                    else v=raw3(f,2*y+dy,2*x+dx);
                    v=bn_relu(v,gain(layer,f),offset(layer,f));
                    if(v>m) m=v;
                end
            s=(layer==0)? SHIFT1:((layer==1)? SHIFT2:SHIFT3);
            golden_pool=m/(2**s);
            if(golden_pool>127) golden_pool=127;
        end
    endfunction

    function automatic integer raw4;
        input integer f,y,x;
        integer c,r,k,sy,sx,a;
        begin
            raw4=b3(f);
            for(c=0;c<16;c=c+1)
                for(r=0;r<5;r=r+1)
                    for(k=0;k<5;k=k+1) begin
                        sy=y+r-2; sx=x+k-2;
                        if(sy>=0 && sy<16 && sx>=0 && sx<16) begin
                            a=$signed(ref3[c*256+sy*16+sx]);
                            raw4=raw4+a*w3(f,c,r,k);
                        end
                    end
        end
    endfunction
    function automatic integer golden_pool4;
        input integer f,y,x;
        integer dy,dx,v,m;
        begin
            m=0;
            for(dy=0;dy<4;dy=dy+1)
                for(dx=0;dx<4;dx=dx+1) begin
                    v=bn_relu(raw4(f,4*y+dy,4*x+dx),gain3(f),offset3(f));
                    if(v>m) m=v;
                end
            golden_pool4=m/(2**SHIFT4);
            if(golden_pool4>127) golden_pool4=127;
        end
    endfunction

    // New synthetic weights: nonzero signs and address-dependent values.
    function automatic integer wfc1;
        input integer neuron, feature;
        begin wfc1=(7*neuron+3*feature+(neuron*feature)%13)%9-4; end
    endfunction
    function automatic integer bfc1;
        input integer neuron;
        begin bfc1=37*neuron-250; end
    endfunction
    function automatic integer raw_fc1;
        input integer neuron;
        integer i,a;
        begin
            raw_fc1=bfc1(neuron);
            for(i=0;i<256;i=i+1) begin
                a=$signed(ref4[i]);
                raw_fc1=raw_fc1+a*wfc1(neuron,i);
            end
        end
    endfunction
    function automatic integer quant_fc1;
        input integer raw;
        integer q;
        begin
            q=(raw<0)?0:raw/(2**SHIFT_FC1);
            quant_fc1=(q>127)?127:q;
        end
    endfunction

    task automatic fail;
        input [8*96-1:0] msg;
        begin
            errors=errors+1;
            if(errors<=20) $display("[FAIL] %0s t=%0t",msg,$time);
        end
    endtask
    task automatic cfg;
        input [2:0] layer;
        input [2:0] bank;
        input integer addr,value;
        begin
            @(negedge clk);
            cfg_layer=layer; cfg_bank=bank; cfg_addr=addr;
            cfg_wdata=value; cfg_we=1;
            #1;
            if(cfg_ready!==1'b1) fail("configuration not ready");
            @(posedge clk); #1;
        end
    endtask

    // Observe the signals accepted at each rising edge, before NBA updates.
    // Distinct, private indices avoid sharing the stimulus loop variables.
    always @(posedge clk) begin : MONITOR
        integer ef,ey,ex,got;
        if(rst_n) begin
            if(dut.u_backbone.u_conv1234.u_conv123.u_conv12.c1_start) starts1=starts1+1;
            if(dut.u_backbone.u_conv1234.u_conv123.u_conv12.c2_start) begin
                starts2=starts2+1;
                if(copies!=32768 || n1!=32768) fail("Conv2 start before all IFMap writes");
            end
            if(busy && cfg_ready!==1'b0) fail("cfg_ready asserted during busy");
            if(dut.u_backbone.u_conv1234.u_conv123.u_conv12.c1_valid) begin
                if(n1>=32768) fail("extra Conv1 output");
                else begin
                    ef=n1/4096; ey=(n1%4096)/64; ex=n1%64;
                    if(dut.u_backbone.u_conv1234.u_conv123.u_conv12.c1_filter!==ef[2:0] || dut.u_backbone.u_conv1234.u_conv123.u_conv12.c1_y!==ey[6:0] || dut.u_backbone.u_conv1234.u_conv123.u_conv12.c1_x!==ex[6:0])
                        fail("Conv1 coordinate/order mismatch");
                    if(dut.u_backbone.u_conv1234.u_conv123.u_conv12.c1_data!==ref1[n1]) begin
                        if(errors<20) $display("Conv1 addr=%0d got=%0d expected=%0d",n1,dut.u_backbone.u_conv1234.u_conv123.u_conv12.c1_data,ref1[n1]);
                        fail("Conv1 value mismatch");
                    end
                    got=$signed(dut.u_backbone.u_conv1234.u_conv123.u_conv12.c1_data); sum1=sum1+got;
                    n1=n1+1;
                    if(n1%4096==0) begin
                        $display("Conv1 filter %0d: outputs=%0d checksum=%0d",ef,n1,sum1);
                        sum1=0;
                    end
                end
            end
            if(dut.u_backbone.u_conv1234.u_conv123.u_conv12.copy_write) begin
                if(copies>=32768) fail("extra inter-layer write");
                else begin
                    if(dut.u_backbone.u_conv1234.u_conv123.u_conv12.c2_cfg_we!==1'b1 || dut.u_backbone.u_conv1234.u_conv123.u_conv12.c2_cfg_bank!==3'd0 ||
                       dut.u_backbone.u_conv1234.u_conv123.u_conv12.c2_cfg_addr!==copies[15:0]) fail("copy address or write enable mismatch");
                    if(dut.u_backbone.u_conv1234.u_conv123.u_conv12.c2_cfg_wdata!=={{24{ref1[copies][7]}},ref1[copies]}) begin
                        if(errors<20) $display("Copy addr=%0d got=%0d expected=%0d",copies,dut.u_backbone.u_conv1234.u_conv123.u_conv12.c2_cfg_wdata,ref1[copies]);
                        fail("copy data mismatch");
                    end
                    copies=copies+1;
                    if(copies==32768) $display("Inter-layer transfer: %0d bytes checked",copies);
                end
            end
            if(dut.u_backbone.u_conv1234.u_conv123.c2_valid) begin
                if(n2>=8192) fail("extra Conv2 output");
                else begin
                    ef=n2/1024; ey=(n2%1024)/32; ex=n2%32;
                    if(dut.u_backbone.u_conv1234.u_conv123.c2_filter!==ef[2:0] || dut.u_backbone.u_conv1234.u_conv123.c2_y!==ey[5:0] || dut.u_backbone.u_conv1234.u_conv123.c2_x!==ex[5:0])
                        fail("Conv2 coordinate/order mismatch");
                    if(dut.u_backbone.u_conv1234.u_conv123.c2_data!==ref2[n2]) begin
                        if(errors<20) $display("Conv2 addr=%0d got=%0d expected=%0d",n2,dut.u_backbone.u_conv1234.u_conv123.c2_data,ref2[n2]);
                        fail("Conv2 value mismatch");
                    end
                    got=$signed(dut.u_backbone.u_conv1234.u_conv123.c2_data); sum2=sum2+got;
                    n2=n2+1;
                    if(n2%1024==0) begin
                        $display("Conv2 filter %0d: outputs=%0d checksum=%0d",ef,n2,sum2);
                        sum2=0;
                    end
                end
            end
            if(dut.u_backbone.u_conv1234.u_conv123.c12_done && (n2!=8192 || dut.u_backbone.u_conv1234.u_conv123.u_conv12.c2_pool_count!==14'd8192))
                fail("early Conv12 done");
            if(dut.u_backbone.u_conv1234.u_conv123.c3_start) begin
                starts3=starts3+1;
                if(copies23!=8192 || n2!=8192) fail("Conv3 start before all IFMap writes");
            end
            if(busy && cfg_we) begin
                busy_cfg_attempts=busy_cfg_attempts+1;
                if(dut.u_backbone.u_conv1234.u_conv123.c12_cfg_we!==1'b0 || dut.u_backbone.u_conv1234.u_conv123.c3_external_we!==1'b0)
                    fail("external configuration leaked while busy");
            end
            if(dut.u_backbone.u_conv1234.u_conv123.copy_write) begin
                if(copies23>=8192) fail("extra Conv2->Conv3 write");
                else begin
                    if(dut.u_backbone.u_conv1234.u_conv123.c3_cfg_we!==1'b1 || dut.u_backbone.u_conv1234.u_conv123.c3_cfg_bank!==3'd0 ||
                       dut.u_backbone.u_conv1234.u_conv123.c3_cfg_addr!==copies23[15:0]) fail("Conv2->Conv3 copy address mismatch");
                    if(dut.u_backbone.u_conv1234.u_conv123.c3_cfg_wdata!=={{24{ref2[copies23][7]}},ref2[copies23]})
                        fail("Conv2->Conv3 copy data mismatch");
                    copies23=copies23+1;
                    if(copies23==8192) $display("Conv2->Conv3 transfer: %0d bytes checked",copies23);
                end
            end
            if(dut.u_backbone.u_conv1234.c3_valid) begin
                if(n3>=4096) fail("extra Conv3 output");
                else begin
                    ef=n3/256; ey=(n3%256)/16; ex=n3%16;
                    if(dut.u_backbone.u_conv1234.c3_filter!==ef[3:0] || dut.u_backbone.u_conv1234.c3_y!==ey[4:0] || dut.u_backbone.u_conv1234.c3_x!==ex[4:0])
                        fail("Conv3 coordinate/order mismatch");
                    if(dut.u_backbone.u_conv1234.c3_data!==ref3[n3]) begin
                        if(errors<20) $display("Conv3 addr=%0d got=%0d expected=%0d",n3,dut.u_backbone.u_conv1234.c3_data,ref3[n3]);
                        fail("Conv3 value mismatch");
                    end
                    got=$signed(dut.u_backbone.u_conv1234.c3_data); sum3=sum3+got;
                    if(got==0) zeros3=zeros3+1;
                    if(got==127) max3=max3+1;
                    n3=n3+1;
                    if(n3%256==0) begin
                        $display("Conv3 filter %0d: outputs=%0d checksum=%0d",ef,n3,sum3);
                        sum3=0;
                    end
                end
            end
            if(dut.u_backbone.u_conv1234.c123_done) begin
                dones123=dones123+1;
                if(n3!=4096 || dut.u_backbone.u_conv1234.u_conv123.c3_pool_count!==13'd4096)
                    fail("early Conv123 done");
            end
            if(dut.u_backbone.u_conv1234.copy_write) begin
                if(copies34>=4096) fail("extra Conv3->Conv4 write");
                else begin
                    if(dut.u_backbone.u_conv1234.c4_cfg_we!==1'b1 || dut.u_backbone.u_conv1234.c4_cfg_bank!==3'd0 ||
                       dut.u_backbone.u_conv1234.c4_cfg_addr!==copies34[15:0]) fail("Conv3->Conv4 copy address mismatch");
                    if(dut.u_backbone.u_conv1234.c4_cfg_wdata!=={{24{ref3[copies34][7]}},ref3[copies34]})
                        fail("Conv3->Conv4 copy data mismatch");
                    copies34=copies34+1;
                    if(copies34==4096) $display("Conv3->Conv4 transfer: %0d bytes checked",copies34);
                end
            end
            if(dut.u_backbone.u_conv1234.c4_start) begin
                starts4=starts4+1;
                if(copies34!=4096 || n3!=4096 || dones123!=1)
                    fail("Conv4 start before all IFMap writes");
            end
            if(busy && cfg_we) begin
                if(dut.u_backbone.u_conv1234.c123_cfg_we!==1'b0 || dut.u_backbone.u_conv1234.c4_external_we!==1'b0)
                    fail("outer external configuration leaked while busy");
            end
            if(dut.u_backbone.c4_valid) begin
                if(n4>=256) fail("extra Conv4 output");
                else begin
                    ef=n4/16; ey=(n4%16)/4; ex=n4%4;
                    if(dut.u_backbone.c4_filter!==ef[3:0] || dut.u_backbone.c4_y!==ey[3:0] || dut.u_backbone.c4_x!==ex[3:0])
                        fail("Conv4 coordinate/order mismatch");
                    if(dut.u_backbone.c4_data!==ref4[n4]) begin
                        if(errors<20) $display("Conv4 addr=%0d got=%0d expected=%0d",n4,dut.u_backbone.c4_data,ref4[n4]);
                        fail("Conv4 value mismatch");
                    end
                    got=$signed(dut.u_backbone.c4_data); sum4=sum4+got;
                    if(got==0) zeros4=zeros4+1;
                    if(got==127) max4=max4+1;
                    n4=n4+1;
                    if(n4%16==0) begin
                        $display("Conv4 filter %0d: outputs=%0d checksum=%0d",ef,n4,sum4);
                        sum4=0;
                    end
                end
            end
            if(dut.u_backbone.c1234_done) begin
                dones1234=dones1234+1;
                if(n4!=256 || dut.u_backbone.u_conv1234.c4_pool_count!==9'd256)
                    fail("early Conv1234 done");
            end
            if(busy && cfg_we) begin
                if(dut.u_backbone.c1234_cfg_we!==1'b0 || dut.u_backbone.fc1_external_we!==1'b0)
                    fail("new outer external configuration leaked while busy");
            end
            if(dut.u_backbone.fc1_external_we) begin
                if(cfg_bank==3'd1) fc1_weight_writes=fc1_weight_writes+1;
                if(cfg_bank==3'd2) fc1_bias_writes=fc1_bias_writes+1;
            end
            if(dut.u_backbone.copy_write) begin
                if(copies4fc1>=256) fail("extra Conv4->FC1 write");
                else begin
                    if(dut.u_backbone.fc1_cfg_we!==1'b1 || dut.u_backbone.fc1_cfg_bank!==3'd0 ||
                       dut.u_backbone.fc1_cfg_addr!==copies4fc1[15:0]) fail("Conv4->FC1 copy address mismatch");
                    if(dut.u_backbone.fc1_cfg_wdata!=={{24{ref4[copies4fc1][7]}},ref4[copies4fc1]})
                        fail("Conv4->FC1 copy data mismatch");
                    copies4fc1=copies4fc1+1;
                    if(copies4fc1==256) $display("Conv4->FC1 transfer: %0d bytes checked",copies4fc1);
                end
            end
            if(dut.u_backbone.fc1_start) begin
                startsfc1=startsfc1+1;
                if(copies4fc1!=256 || n4!=256 || dones1234!=1)
                    fail("FC1 start before all activation writes");
            end
            if(dut.u_backbone.u_fc1.u_fc.mac_valid) fc1_mac_cycles=fc1_mac_cycles+1;
            if(dut.u_backbone.u_fc1.output_write) begin
                if(rawfc1>=16) fail("extra FC1 raw output");
                else begin
                    if(dut.u_backbone.u_fc1.core_neuron!==rawfc1[3:0]) fail("FC1 raw order mismatch");
                    if(dut.u_backbone.u_fc1.core_data!==ref_raw_fc1[rawfc1]) begin
                        if(errors<20) $display("FC1 raw neuron=%0d got=%0d expected=%0d",rawfc1,dut.u_backbone.u_fc1.core_data,ref_raw_fc1[rawfc1]);
                        fail("FC1 raw mismatch");
                    end
                    if(dut.u_backbone.u_fc1.relu_data!==((ref_raw_fc1[rawfc1]<0)?32'sd0:ref_raw_fc1[rawfc1])) fail("FC1 ReLU mismatch");
                    relufc1=relufc1+1;
                    if(dut.u_backbone.u_fc1.quant_data!==ref_fc1[rawfc1]) fail("FC1 requant mismatch");
                    quantfc1=quantfc1+1;
                    if($signed(dut.u_backbone.u_fc1.relu_data)/(2**SHIFT_FC1)>127) clippedfc1=clippedfc1+1;
                    $display("FC1 neuron %0d: raw=%0d relu=%0d int8=%0d",rawfc1,dut.u_backbone.u_fc1.core_data,dut.u_backbone.u_fc1.relu_data,dut.u_backbone.u_fc1.quant_data);
                    rawfc1=rawfc1+1;
                end
            end
            if(dut.fc1_valid) begin
                if(nfc1>=16) fail("extra FC1 INT8 output");
                else begin
                    if(dut.fc1_neuron!==nfc1[3:0] || dut.fc1_data!==ref_fc1[nfc1]) fail("FC1 stream mismatch");
                    if(dut.fc1_data==0) zerosfc1=zerosfc1+1;
                    if(dut.fc1_data==127) maxfc1=maxfc1+1;
                    nfc1=nfc1+1;
                end
            end
            if(dut.c5_done) begin
                dones5=dones5+1;
                if(nfc1!=16 || dut.u_backbone.fc1_output_count!==5'd16) fail("early five-layer done");
            end
            cycles=cycles+1;
            if(busy && cfg_we) begin
                if(dut.c5_cfg_we!==1'b0 || dut.fc2_external_we!==1'b0)
                    fail("final external configuration leaked while busy");
            end
            if(dut.fc2_external_we) begin
                if(cfg_bank==3'd1) fc2_weight_writes=fc2_weight_writes+1;
                if(cfg_bank==3'd2) fc2_bias_writes=fc2_bias_writes+1;
            end
            if(dut.copy_write) begin
                if(copies12fc>=16) fail("extra FC1->FC2 write");
                else begin
                    if(dut.fc2_cfg_we!==1'b1 || dut.fc2_ready!==1'b1 ||
                       dut.fc2_cfg_bank!==3'd0 || dut.fc2_cfg_addr!==copies12fc[15:0] ||
                       dut.u_fc2.u_fc.activation_we!==1'b1) fail("FC1->FC2 copy address/enable mismatch");
                    if(dut.fc2_cfg_wdata!=={{24{ref_fc1[copies12fc][7]}},ref_fc1[copies12fc]})
                        fail("FC1->FC2 copy data mismatch");
                    copies12fc=copies12fc+1;
                    if(copies12fc==16) $display("FC1->FC2 transfer: %0d bytes checked",copies12fc);
                end
            end
            if(dut.fc2_start) begin
                startsfc2=startsfc2+1;
                start_fc2_cycle=cycles;
                if(copies12fc!=16 || nfc1!=16 || dones5!=1 || dut.copy_count!==5'd16)
                    fail("FC2 start before all activation writes");
            end
            if(dut.u_fc2.u_fc.clear_sum) fc2_clear_cycles=fc2_clear_cycles+1;
            if(dut.u_fc2.u_fc.mem_rd_en) begin
                if(fc2_mem_reads>=4 || dut.u_fc2.u_fc.activation_raddr!==fc2_mem_reads[1:0] ||
                   dut.u_fc2.u_fc.weight_raddr!==fc2_mem_reads[1:0]) fail("FC2 read address mismatch");
                fc2_mem_reads=fc2_mem_reads+1;
            end
            if(dut.u_fc2.u_fc.mac_valid) begin
                if(fc2_mac_cycles>=4 || dut.u_fc2.u_fc.mac_feature_idx!==fc2_mac_cycles[1:0] ||
                   dut.u_fc2.u_fc.row_valid!==4'b0011) fail("FC2 MAC index or row mask mismatch");
                fc2_mac_cycles=fc2_mac_cycles+1;
            end
            if(dut.u_fc2.output_write) begin
                if(rawfc2>=2) fail("extra FC2 core output");
                else begin
                    if(dut.u_fc2.core_neuron!==rawfc2[0] || dut.u_fc2.core_data!==ref_logit[rawfc2])
                        fail("FC2 core logit mismatch");
                    rawfc2=rawfc2+1;
                end
            end
            if(out_valid) begin
                if(nfc2>=2) fail("extra FC2 logit stream output");
                else begin
                    if(out_neuron!==nfc2[0] || out_data!==ref_logit[nfc2]) fail("FC2 stream mismatch");
                    $display("FC2 neuron %0d: logit=%0d",nfc2,out_data);
                    nfc2=nfc2+1;
                end
            end
            if(dut.fc2_class_valid) child_class_pulses=child_class_pulses+1;
            if(dut.fc2_done) begin
                child_dones=child_dones+1;
                if(dut.fc2_class_valid!==1'b1 || predicted_class!==ref_class || nfc2!=2)
                    fail("FC2 child completion mismatch");
                // Monitor samples pre-NBA. Child DONE is sampled 11 edges
                // after START, i.e. DONE rose 10 clock periods after START.
                if(cycles-start_fc2_cycle!=11) fail("FC2 stage latency mismatch");
            end
            if(class_valid) begin
                class_pulses=class_pulses+1;
                if(predicted_class!==ref_class || nfc2!=2) fail("classification mismatch");
                $display("Predicted class = %0d",predicted_class);
            end
            if(class_valid!==done) fail("class_valid not aligned with top done");
            if(done) begin
                dones=dones+1;
                if(nfc2!=2 || dut.fc2_output_count!==2'd2 || child_dones!=1)
                    fail("early final top done");
            end
        end
    end

    integer f,c,y,x,r,k,idx;
    initial begin
        #1 rst_n=0;
        repeat(3) @(negedge clk);
        rst_n=1;
        $display("MESO4 CONV1 + CONV2 + CONV3 + CONV4 + FC1 + FC2 TEST START");
        $display("Building independent reference feature maps");
        for(f=0;f<8;f=f+1)
            for(y=0;y<64;y=y+1)
                for(x=0;x<64;x=x+1)
                    ref1[f*4096+y*64+x]=golden_pool(0,f,y,x);
        for(f=0;f<8;f=f+1)
            for(y=0;y<32;y=y+1)
                for(x=0;x<32;x=x+1)
                    ref2[f*1024+y*32+x]=golden_pool(1,f,y,x);

        for(f=0;f<16;f=f+1)
            for(y=0;y<16;y=y+1)
                for(x=0;x<16;x=x+1)
                    ref3[f*256+y*16+x]=golden_pool(2,f,y,x);

        for(f=0;f<16;f=f+1)
            for(y=0;y<4;y=y+1)
                for(x=0;x<4;x=x+1)
                    ref4[f*16+y*4+x]=golden_pool4(f,y,x);
        for(f=0;f<16;f=f+1) begin
            ref_raw_fc1[f]=raw_fc1(f);
            ref_fc1[f]=quant_fc1(ref_raw_fc1[f]);
        end
        for(f=0;f<2;f=f+1) ref_logit[f]=raw_fc2(f);
        ref_class=($signed(ref_logit[1])>$signed(ref_logit[0]));
        $display("Loading RGB image and all six layers' parameters");
        for(c=0;c<3;c=c+1)
            for(y=0;y<128;y=y+1)
                for(x=0;x<128;x=x+1)
                    cfg(0,0,c*16384+y*128+x,image_value(c,y,x));
        for(f=0;f<8;f=f+1) begin
            for(c=0;c<3;c=c+1)
                for(r=0;r<3;r=r+1)
                    for(k=0;k<3;k=k+1)
                        cfg(0,1,f*27+c*9+r*3+k,w1(f,c,r,k));
            cfg(0,2,f,b1(f)); cfg(0,3,f,gain(0,f)); cfg(0,4,f,offset(0,f));
            for(c=0;c<8;c=c+1)
                for(r=0;r<5;r=r+1)
                    for(k=0;k<5;k=k+1)
                        cfg(1,1,f*200+c*25+r*5+k,w2(f,c,r,k));
            cfg(1,2,f,b2(f)); cfg(1,3,f,gain(1,f)); cfg(1,4,f,offset(1,f));
        end
        for(f=0;f<16;f=f+1) begin
            for(c=0;c<8;c=c+1)
                for(r=0;r<5;r=r+1)
                    for(k=0;k<5;k=k+1)
                        cfg(2,1,f*200+c*25+r*5+k,w3(f,c,r,k));
            cfg(2,2,f,b3(f)); cfg(2,3,f,gain(2,f)); cfg(2,4,f,offset(2,f));
        end
        for(f=0;f<16;f=f+1) begin
            for(c=0;c<16;c=c+1)
                for(r=0;r<5;r=r+1)
                    for(k=0;k<5;k=k+1)
                        cfg(3,1,f*400+c*25+r*5+k,w3(f,c,r,k));
            cfg(3,2,f,b3(f)); cfg(3,3,f,gain3(f)); cfg(3,4,f,offset3(f));
        end
        for(f=0;f<16;f=f+1) begin
            for(idx=0;idx<256;idx=idx+1) cfg(4,1,f*256+idx,wfc1(f,idx));
            cfg(4,2,f,bfc1(f));
        end
        for(f=0;f<2;f=f+1) begin
            for(idx=0;idx<16;idx=idx+1) cfg(5,1,f*16+idx,wfc2(f,idx));
            cfg(5,2,f,bfc2(f));
        end
        // All inputs except Conv1 are populated by internal transfers.
        @(negedge clk); cfg_we=0; start=1;
        @(negedge clk); start=0;
        // Poison a Conv3 weight while busy; it must not be accepted.
        cfg_we=1; cfg_layer=2; cfg_bank=1; cfg_addr=0; cfg_wdata=99;
        @(negedge clk); cfg_we=0;
        // Poison Conv4 weight during the first internal copy write.
        wait(dut.u_backbone.u_conv1234.copy_write===1'b1);
        @(negedge clk);
        cfg_we=1; cfg_layer=3; cfg_bank=1; cfg_addr=0; cfg_wdata=99;
        @(negedge clk); cfg_we=0;
        // Attempt to overwrite FC1 weight during Conv4->FC1 copy.
        wait(dut.u_backbone.copy_write===1'b1);
        @(negedge clk);
        cfg_we=1; cfg_layer=4; cfg_bank=1; cfg_addr=0; cfg_wdata=99;
        @(negedge clk); cfg_we=0;
        // Attempt to overwrite FC2 weights during FC1 -> FC2 copy.
        wait(dut.copy_write===1'b1);
        @(negedge clk);
        cfg_we=1; cfg_layer=5; cfg_bank=1; cfg_addr=2; cfg_wdata=99;
        @(negedge clk); cfg_we=0;
        wait(done===1'b1);
        repeat(2) @(negedge clk);
        $display("Reading both final logit RAM locations");
        for(idx=0;idx<2;idx=idx+1) begin
            @(negedge clk); rd_addr=idx[0];
            @(posedge clk); #1;
            if(rd_data!==ref_logit[idx]) begin
                if(errors<20) $display("Readback addr=%0d got=%0d expected=%0d",idx,rd_data,ref_logit[idx]);
                fail("final RAM readback mismatch");
            end
            reads=reads+1;
        end
        if(n1!=32768 || copies!=32768 || n2!=8192 || copies23!=8192 || n3!=4096 || copies34!=4096 || n4!=256 || copies4fc1!=256 || rawfc1!=16 || relufc1!=16 || quantfc1!=16 || nfc1!=16 || copies12fc!=16 || rawfc2!=2 || nfc2!=2 || reads!=2)
            fail("incorrect output/copy/read count");
        if(dut.u_backbone.u_conv1234.u_conv123.u_conv12.copy_count!==16'd32768 || dut.u_backbone.u_conv1234.u_conv123.u_conv12.c1_pool_count!==16'd32768 ||
           dut.u_backbone.u_conv1234.u_conv123.u_conv12.c2_pool_count!==14'd8192 || dut.u_backbone.u_conv1234.u_conv123.copy_count!==14'd8192 ||
           dut.u_backbone.u_conv1234.u_conv123.c3_pool_count!==13'd4096 || dut.u_backbone.u_conv1234.copy_count!==13'd4096 ||
           dut.u_backbone.u_conv1234.c4_pool_count!==9'd256 || dut.u_backbone.copy_count!==9'd256 || dut.u_backbone.fc1_output_count!==5'd16 || dut.copy_count!==5'd16 || dut.fc2_output_count!==2'd2) fail("DUT count mismatch");
        if(dut.u_backbone.u_conv1234.u_conv123.u_conv12.c1_mac_count!==22'd3538944 || dut.u_backbone.u_conv1234.u_conv123.u_conv12.c2_mac_count!==23'd6553600 ||
           dut.u_backbone.u_conv1234.u_conv123.c3_mac_count!==22'd3276800 || dut.u_backbone.u_conv1234.c4_mac_count!==21'd1638400 || dut.u_backbone.fc1_mac_count!==13'd4096 || fc1_mac_cycles!=256 || dut.fc2_mac_count!==6'd32 || fc2_mac_cycles!=4 || fc2_mem_reads!=4 || fc2_clear_cycles!=1) fail("MAC count mismatch");
        if(starts1!=1 || starts2!=1 || starts3!=1 || starts4!=1 || startsfc1!=1 || dones123!=1 || dones1234!=1 || dones5!=1 || startsfc2!=1 || child_dones!=1 || child_class_pulses!=1 || class_pulses!=1 || dones!=1) fail("start/done pulse count mismatch");
        if(busy_cfg_attempts!=4) fail("busy config test count mismatch");
        if(fc1_weight_writes!=4096 || fc1_bias_writes!=16) fail("FC1 configuration count mismatch");
        if(fc2_weight_writes!=32 || fc2_bias_writes!=2) fail("FC2 configuration count mismatch");
        if(predicted_class!==ref_class) fail("final class not retained");
        if(busy!==1'b0 || cfg_ready!==1'b1) fail("top not idle after done");
        $display("====================================");
        $display("Conv1 INT8 outputs = %0d",n1);
        $display("Conv1->Conv2 writes = %0d",copies);
        $display("Conv2 INT8 outputs = %0d",n2);
        $display("Conv2->Conv3 writes = %0d",copies23);
        $display("Conv3 INT8 outputs = %0d",n3);
        $display("Conv3->Conv4 writes = %0d",copies34);
        $display("Conv4 INT8 outputs = %0d",n4);
        $display("Conv4->FC1 writes = %0d",copies4fc1);
        $display("FC1 weight config writes = %0d, bias config writes = %0d",fc1_weight_writes,fc1_bias_writes);
        $display("FC1 raw outputs = %0d",rawfc1);
        $display("FC1 ReLU checks = %0d",relufc1);
        $display("FC1 Requant checks = %0d",quantfc1);
        $display("FC1 INT8 outputs = %0d",nfc1);
        $display("FC1->FC2 writes = %0d",copies12fc);
        $display("FC2 weight config writes = %0d, bias config writes = %0d",fc2_weight_writes,fc2_bias_writes);
        $display("FC2 raw logits = %0d",rawfc2);
        $display("FC2 INT32 outputs = %0d",nfc2);
        $display("Final RAM readback checks = %0d",reads);
        $display("FC2 memory reads = %0d, MAC cycles = %0d, clear cycles = %0d",fc2_mem_reads,fc2_mac_cycles,fc2_clear_cycles);
        $display("FC2 child DONE pulses = %0d, class_valid pulses = %0d",child_dones,child_class_pulses);
        $display("Top class_valid pulses = %0d",class_pulses);
        $display("Final predicted class = %0d",predicted_class);
        $display("FC1 zero outputs = %0d",zerosfc1);
        $display("FC1 outputs equal 127 = %0d",maxfc1);
        $display("FC1 clipped outputs = %0d",clippedfc1);
        $display("FC1 MAC cycles = %0d",fc1_mac_cycles);
        $display("Conv4 zero outputs = %0d",zeros4);
        $display("Conv4 outputs equal 127 = %0d",max4);
        $display("Conv3 zero outputs = %0d",zeros3);
        $display("Conv3 outputs equal 127 = %0d",max3);
        $display("Conv1 MACs = %0d",dut.u_backbone.u_conv1234.u_conv123.u_conv12.c1_mac_count);
        $display("Conv2 MACs = %0d",dut.u_backbone.u_conv1234.u_conv123.u_conv12.c2_mac_count);
        $display("Conv3 MACs = %0d",dut.u_backbone.u_conv1234.u_conv123.c3_mac_count);
        $display("Conv4 MACs = %0d",dut.u_backbone.u_conv1234.c4_mac_count);
        $display("FC1 MACs = %0d",dut.u_backbone.fc1_mac_count);
        $display("FC2 MACs = %0d",dut.fc2_mac_count);
        $display("Total scheduled MACs = %0d",{2'b00,dut.u_backbone.u_conv1234.u_conv123.u_conv12.c1_mac_count}+{1'b0,dut.u_backbone.u_conv1234.u_conv123.u_conv12.c2_mac_count}+{2'b00,dut.u_backbone.u_conv1234.u_conv123.c3_mac_count}+{3'b000,dut.u_backbone.u_conv1234.c4_mac_count}+{11'b0,dut.u_backbone.fc1_mac_count}+{18'b0,dut.fc2_mac_count});
        $display("Conv1 starts = %0d, Conv2 starts = %0d, Conv3 starts = %0d, Conv4 starts = %0d, FC1 starts = %0d, FC2 starts = %0d, DONE pulses = %0d",starts1,starts2,starts3,starts4,startsfc1,startsfc2,dones);
        $display("Blocked external configuration cycles = %0d",busy_cfg_attempts);
        $display("Total errors = %0d",errors);
        if(errors==0) $display("ALL MESO4 CONV1 CONV2 CONV3 CONV4 FC1 FC2 TESTS PASSED!");
        else $display("MESO4 CONV1 CONV2 CONV3 CONV4 FC1 FC2 TEST FAILED!");
        $display("====================================");
        $finish;
    end
    initial begin
        #500000000;
        $display("[TIMEOUT] state=%0d Conv1=%0d copy12=%0d Conv2=%0d copy23=%0d Conv3=%0d copy34=%0d Conv4=%0d copy4fc1=%0d FC1=%0d copyfc12=%0d FC2=%0d",dut.state,n1,copies,n2,copies23,n3,copies34,n4,copies4fc1,nfc1,copies12fc,nfc2);
        $display("MESO4 CONV1 CONV2 CONV3 CONV4 FC1 FC2 TEST FAILED (TIMEOUT)!");
        $finish;
    end
endmodule
